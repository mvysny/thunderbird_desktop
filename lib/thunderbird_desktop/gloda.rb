# frozen_string_literal: true

require 'monitor'
require 'sqlite3'

module ThunderbirdDesktop
  # Provides queryable access to Thunderbird's Gloda index
  # (+global-messages-db.sqlite+) — a *pre-decoded corpus*: Gloda has already
  # MIME-decoded, HTML-stripped, and split every message into body / subject /
  # attachment-names / author / recipients, and keeps it fresh for free. This
  # is the *service*: it snapshots the locked live file, builds an ephemeral
  # FTS5 index into the copy when a query first needs one, tracks freshness, and
  # hands out a current connection. Two views do the querying:
  #
  #   gloda = Gloda.new(gloda_path: profile.gloda_path, cache_dir: dir)
  #   gloda.available?                       # is the Gloda file present?
  #   Gloda::Mail.new(gloda: gloda)          # mail search + read
  #   Contacts.new(gloda: gloda)             # name → address + novelty
  #   gloda.close                            # closes the snapshot connection
  #
  # A view queries through {#with_fresh_db}; it never caches the connection
  # (a rebuild reopens it). It never touches the locked live file — it
  # works against a {DatabaseSnapshot} copy and builds its own FTS5 index into that
  # copy (Gloda's own +messagesText+ is an fts3 vtable behind the custom
  # +mozporter+ tokenizer, which the sqlite3 gem can't open).
  #
  # This service is *specific to Gloda's schema* — the FTS5 index it builds is
  # over Gloda's decoded columns (+c0body+ … +c4recipients+), so it is not a
  # generic SQLite handle and does not serve the calendar DBs ({Calendar} has
  # its own {DatabaseSnapshot} + backend).
  #
  # == Freshness & consistency (one signal)
  #
  # Each {#with_fresh_db} first asks whether the {DatabaseSnapshot} the
  # copy+index were built from is still current; if not, a fresh one is
  # taken, and the next full-text query rebuilds the FTS5 index (~1 s).
  # Between changes it's a header read and a no-op. The generation moves on any Gloda write, read/star/tag
  # flips during triage included, so a rebuild can fire mid-conversation.
  # Don't gate it on content (+max(id)+ / +count(*)+ / +sum(deleted)+):
  # Gloda rewrites a moved message's +folderID+ in place and re-indexes a
  # late-downloaded body in place, moving none of those, so the folder
  # filter and the attachment read would go stale. See {DatabaseSnapshot}.
  #
  # Holds no external state beyond its own snapshot + connection, but {#close}
  # is required for orderly teardown.
  #
  # == Sharing
  #
  # Safe to share between threads, and better shared: the snapshot copy and
  # the ~1 s FTS5 rebuild are then paid once for the machine, not once each.
  # Two contracts come with that:
  #
  # * The lock is held **across the caller's block**. Releasing it at the
  #   +yield+ would hand out exactly the connection a rebuild then closes, so
  #   a rebuild parks a second caller for ~1 s — the cost it would have paid
  #   alone anyway; every other query is local SQLite.
  # * {#close} needs no refcount: it drops the fd, and the next
  #   {#with_fresh_db} reopens the same copy. A co-owner pays a rebuild,
  #   never a failure.
  #
  # The +cache_dir+ is what must stay unshared — two instances over one
  # snapshot path +cp -f+ under each other's open fd.
  #
  # @api private
  class Gloda
    # How much of one body part Gloda keeps: it indexes with +saneBodySize+,
    # Thunderbird's +MAX_SANE_BODY_PART_SIZE+ (+MimeMessageEmitter.sys.mjs+). A
    # plain-text body this long was cut there.
    #
    # @return [Integer] UTF-16 code units, as JavaScript counts a text's length;
    #   Thunderbird's comment says bytes.
    PART_CAP = 20 * 1024

    # Whether a mail's body looks cut at {PART_CAP}, or up to 2 below it: Gloda
    # drops the newlines at the end after it counted them, and a cut often falls
    # between two paragraphs. It misses a cut in a longer run of empty lines, and
    # that of an HTML mail, whose markup counted too. It also takes a whole mail
    # for cut whose texts are only together this long, as Gloda joins them: one of
    # 12,000 characters that forwards another of 12,000 as an attachment.
    #
    # @param text [String] the body, as Gloda keeps it.
    # @return [Boolean]
    def self.cut?(text) = Utf8.of(text).encode(Encoding::UTF_16LE).bytesize / 2 >= PART_CAP - 2

    # An address's end: its closing +>+, or a bare one from its +@+ on.
    #
    # @return [Regexp]
    ADDRESS_END = />|@[^\s<>,;"']+/
    private_constant :ADDRESS_END

    # An address where only a header has one: in brackets, the first one, or right after
    # a separator. A name that Gloda adds follows a space.
    #
    # @return [Regexp]
    HEADER_ADDRESS = /
      <\s*[^\s<>]+\s*>                  # Mira <mira@lumo.example>  or  Mira < mira@lumo.example >
      |
      (?:
        \A[^<>,;@]*                     # Mira mira@lumo.example      the first, whatever is before it
        | [,;:]\s* ["']?[^\s<>,;:"@]+   # , sean.o'brien@acme.example
        | [,;:]\s* "[^\s<>"@]*"         # , "john..doe"@docomo.example
      )
      @[^\s<>,;"']+ ["']?
      (?:\s*\([^()<>@]*\))?             # , bob@x.example (Bob Lee)
    /x
    private_constant :HEADER_ADDRESS

    # A header of nothing but an empty group, +undisclosed-recipients: ;+ in the user's language.
    #
    # @return [Regexp]
    NOBODY = /\A[^,;<>@"]*:\s*;(?!\s*,)/
    private_constant :NOBODY

    # Whom each mail went to, by +To+, +Cc+ and +Bcc+ alike, where +c4recipients+
    # has the +To+ ones only. {#with_fresh_db}'s connection has it as a view:
    #
    #   db.execute('SELECT address, name FROM recipients WHERE messageID = 7')
    #   # => [["mira@lumo.example", "Mira Koskinen"], ["bob@x.example", "bob@x.example"]]
    #
    # The address is lowercased. The name is the one in the address book, if
    # the person was there when Gloda first saw the address, or else that first
    # mail's, or else the address. A user who sent a mail to themselves too isn't in
    # it, as Gloda doesn't tell the author from the others.
    #
    # The CROSS JOIN has SQLite pick the people first, so that a condition on them
    # isn't tried again on each of their mails.
    #
    # @return [String]
    RECIPIENTS = <<~SQL
      CREATE TEMP VIEW recipients AS
      SELECT a.messageID, i.id AS identityID, i.value AS address, p.name
      FROM identities i
      LEFT JOIN contacts p ON p.id = i.contactID
      CROSS JOIN messageAttributes a ON a.value = i.id AND a.attributeID =
        (SELECT id FROM attributeDefinitions WHERE extensionName = 'built-in' AND name = 'involves')
      JOIN messagesText_content c ON c.docid = a.messageID
      WHERE i.kind = 'email' AND instr(
        ' ' || replace(replace(replace(lower(coalesce(c.c3author, '')), '<', ' '), '>', ' '), ',', ' ') || ' ',
        ' ' || i.value || ' ') = 0
    SQL
    private_constant :RECIPIENTS

    # Removes the literal +undefined+ that Gloda writes at the end of
    # +c3author+ when the author isn't in the address book, and keeps the name
    # that stands there when they are:
    #
    #   Gloda.strip_undefined('Mira <mira@lumo.example> undefined')  # => "Mira <mira@lumo.example>"
    #   Gloda.strip_undefined('juha@x.example Juha Salo')            # => "juha@x.example Juha Salo"
    #
    # Only what follows the address is touched, so a person named
    # "undefined" survives. A substring filter on the raw column needs no
    # stripping: the suffix never stops a substring from matching.
    #
    # @param cell [String, nil] a +c3author+ value; {strip_names} is for +c4recipients+.
    # @return [String, nil] +cell+ without the suffix; +nil+ stays +nil+.
    def self.strip_undefined(cell)
      return cell unless cell&.match?(ADDRESS_END)

      *start, rest = cell.rpartition(ADDRESS_END)
      [*start, rest.gsub(/ undefined\b/, '')].join
    end

    # Removes the address-book names that Gloda writes at the end of
    # +c4recipients+, an +undefined+ for each person without one:
    #
    #   Gloda.strip_names('Mira <mira@lumo.example>, tomas@garden.example Mira Koskinen undefined Ilse Berg')
    #   # => "Mira <mira@lumo.example>, tomas@garden.example"
    #
    # They would read as the last recipient's, and nothing tells whose they are:
    # Ilse is in the mail's +Cc+. Such a name can be an address too, and is told from a
    # recipient by the space before it. So one like +Pia <pia@old.example>+ or
    # +Lind, pia@old.example+ still passes for a recipient.
    #
    # @param cell [String, nil] a +c4recipients+ value.
    # @return [String, nil] the +To+ header's part of it, +""+ if the mail has none; +nil+ stays +nil+.
    def self.strip_names(cell)
      return cell if cell.nil?
      return '' if cell.start_with?(' ') # only what Gloda adds

      cell[NOBODY] || (cell.match?(HEADER_ADDRESS) ? cell.rpartition(HEADER_ADDRESS).first(2).join : cell)
    end

    # Folds the case of any script, where SQLite's +LIKE+ and +lower+ know only
    # ASCII. {#with_fresh_db}'s connection has it as an SQL function:
    #
    #   Gloda.casefold('MÄKINEN')  # => "mäkinen"
    #   db.execute('SELECT … WHERE instr(casefold(c3author), ?) > 0', ['mäkinen'])
    #
    # @param text [String]
    # @return [String]
    def self.casefold(text) = text.scrub.unicode_normalize(:nfc).downcase(:fold)

    # @param gloda_path [String] path to +global-messages-db.sqlite+.
    # @param cache_dir [String] private 0700 dir for the snapshot copy. Must
    #   be this instance's alone — see the +== Sharing+ section.
    # @return [Gloda]
    def initialize(gloda_path:, cache_dir:)
      @source = gloda_path
      @snapshot = DatabaseSnapshot.new(source: gloda_path, dir: cache_dir)
      @db = nil
      @indexed = false
      @pinned = false
      @lock = Monitor.new
    end

    # @return [Boolean] whether the Gloda index file exists.
    def available? = File.file?(@source)

    # Yield the snapshot connection, guaranteed current. The sole seam the {Gloda::Mail} / {Contacts} views
    # query through; they never cache the returned connection, because a
    # rebuild reopens it.
    #
    #   gloda.with_fresh_db { |db| db.execute('SELECT count(*) FROM messages') }
    #   gloda.with_fresh_db(fts: true) { |db| db.execute("SELECT rowid FROM fts WHERE fts MATCH 'invoice'") }
    #
    # The lock spans the block, so the yielded connection cannot be swapped
    # mid-query (see +== Sharing+).
    #
    # @param fts [Boolean] whether the block queries the +fts+ table, which is
    #   then built first if need be.
    # @yieldparam db [SQLite3::Database] the fresh snapshot connection.
    # @yieldreturn [Object]
    # @return [Object] the block's value.
    # @raise [EmptyIndex] when there is no index file.
    # @raise [Busy] when Thunderbird is busy and no copy exists yet.
    # @raise [UnsupportedSchema]
    # @raise [UnreadableDatabase]
    def with_fresh_db(fts: false)
      on_one_copy do
        translate_errors do
          build_index if fts && !@indexed
          yield @db
        end
      end
    end

    # Answers every {#with_fresh_db} in the block from the same copy, renewed at
    # most once:
    #
    #   gloda.on_one_copy { [mail.folders, mail.search(query: 'invoice', limit: 5)] }
    #
    # While Thunderbird writes, each renewal waits most of a second before it
    # settles for the older copy ({DatabaseSnapshot#refresh}), so several queries
    # that make one answer belong in one block. The lock spans it.
    #
    # @yieldreturn [Object]
    # @return [Object] the block's value.
    # @raise [EmptyIndex] when there is no index file.
    # @raise [Busy] when Thunderbird is busy and no copy exists yet.
    # @raise [UnreadableDatabase]
    def on_one_copy
      @lock.synchronize do
        next yield if @pinned

        translate_errors { ensure_fresh }
        begin
          @pinned = true
          yield
        ensure
          @pinned = false
        end
      end
    end

    # @return [Boolean] whether the index holds no message a search could
    #   return: Thunderbird is still to build it, or its search is off
    #   ({Profile#gloda_setting}).
    # @raise [Busy] as {#with_fresh_db}.
    # @raise [UnreadableDatabase]
    def empty?
      return true unless available?

      with_fresh_db do |db|
        db.get_first_value(<<~SQL).nil?
          SELECT 1 FROM messages m JOIN messagesText_content c ON c.docid = m.id WHERE m.deleted = 0 LIMIT 1
        SQL
      end
    end

    # @return [Integer] the version of the index's schema, 30 in Thunderbird 162.
    # @raise [Busy] as {#with_fresh_db}.
    def schema_version = with_fresh_db { |db| db.get_first_value('PRAGMA user_version') }

    # Close the snapshot connection (the snapshot dir itself is
    # {#delete_snapshot}'s to remove). Idempotent, and safe while another thread shares this
    # instance — the next {#with_fresh_db} reopens.
    #
    # @return [void]
    def close
      @lock.synchronize { close! }
    end

    # {#close}, then delete the copy on disk, for when the program exits. Until
    # then a plain {#close} keeps it, since a co-owner may still be served from
    # it while Thunderbird is busy.
    #
    # @return [void]
    def delete_snapshot
      @lock.synchronize do
        close!
        @snapshot.delete
      end
    end

    private

    # @yieldreturn [Object]
    # @return [Object] the block's value.
    # @raise [UnsupportedSchema]
    # @raise [UnreadableDatabase]
    def translate_errors
      yield
    rescue SQLite3::SQLException => e
      raise UnsupportedSchema.new('mail index', e.message)
    rescue SQLite3::Exception, SystemCallError, DatabaseSnapshot::CopyFailed => e
      raise UnreadableDatabase.new('mail index', e)
    end

    # {#close} for a caller that already holds the lock.
    #
    # @return [void]
    def close!
      @db&.close
      @db = nil
      @indexed = false
    end

    # (Re)take the snapshot iff the live Gloda generation differs from the
    # copy's. While Thunderbird is busy writing, the older copy and its index
    # keep serving. Callers hold the lock.
    #
    # @return [void]
    # @raise [EmptyIndex] when there is no index file.
    # @raise [Busy] when Thunderbird is busy and no copy exists yet.
    def ensure_fresh
      return if @db && @snapshot.current?
      raise EmptyIndex unless @db || available?
      return unless @snapshot.refresh || @db.nil?

      close!
      @db = SQLite3::Database.new(@snapshot.path)
      @db.create_function('casefold', 1) { |func, text| func.result = text && Gloda.casefold(text.to_s) }
      @db.execute(RECIPIENTS)
    end

    # Build an external-content FTS5 index over Gloda's decoded columns into
    # the copy (stores only the index, no second text copy; hits map back by
    # rowid = +messages.id+).
    #
    # @return [void]
    def build_index
      @db.execute(<<~SQL)
        CREATE VIRTUAL TABLE IF NOT EXISTS fts USING fts5(
          c0body, c1subject, c2attachmentNames, c3author, c4recipients,
          content='messagesText_content', content_rowid='docid'
        )
      SQL
      @db.execute("INSERT INTO fts(fts) VALUES('rebuild')")
      @indexed = true
    end
  end
end
