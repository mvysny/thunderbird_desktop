# frozen_string_literal: true

require 'json'
require 'sqlite3'

module ThunderbirdDesktop
  # The people the user has mail from or to: find somebody's address by name,
  # and tell whom the user has written to before.
  #
  #   reader.contacts.search(query: 'jon', limit: 5).hits.map(&:address)  # => ["jon@acme.com", …], best first
  #   reader.contacts.domains_sent_to(['acme.com', 'paypa1.com'])         # => ["acme.com"]
  #
  # It reads the mail index, not Thunderbird's address books.
  #
  # Safe to share between threads: no state of its own, and {Gloda} locks.
  #
  # == Implementation details
  #
  # Both read the decoded +c3author+ / +c4recipients+ columns, where display
  # name and address sit together as each mail wrote them. Those lack the +Cc+ and
  # +Bcc+ people, who come from {Gloda}'s +recipients+ view, with one name for all
  # their mails. Never from +identities+ alone: it holds every author, so a domain
  # that only ever wrote to the user would count as known.
  class Contacts
    # @return [Integer] max matched messages scanned when tallying contact
    #   frequency in {#search} — bounds work on a very common name. The best
    #   matches come first, or the +com+ of an address alone would fill it.
    SCAN = 2000

    # @return [Integer] extra weight a Sent-folder appearance adds over a
    #   received one. "I have *mailed* this person" is the strongest
    #   real-contact signal, and a spoofer is never in your Sent — so this
    #   is what sinks a spoofed one-off below the genuine contact.
    SENT_WEIGHT = 3

    # @return [Integer] Gloda's +indexingPriority+ for a Sent folder.
    SENT_PRIORITY = 60

    # Bracket-agnostic email token: angle brackets, when present, fall
    # outside the class, so +Jon <jon@x>+ and a bare +jon@x+ (name
    # trailing) extract to the same +jon@x+. Commas/semicolons/quotes bound
    # it too, so it never swallows the next recipient or a nickname quote. An
    # apostrophe inside is the address's own: +sean.o'brien@acme.example+.
    #
    # @return [Regexp]
    EMAIL_RE = /[^\s<>,;"'][^\s<>,;"]*@[^\s<>,;"']+/

    # What stands between two separators, and the separator. One inside quotes
    # doesn't count, but quotes never reach over an address: the +"+ of
    # +Bob 5" <bob@x.example>+ is a stray one. Quotes open only a word, or a cell
    # of nothing but +\"+ would take quadratic time.
    #
    # @return [Regexp]
    PIECE = /((?>(?<![^\s,;])"(?>(?:\\.|[^"\\<>@])*)"|[^,;])+)([,;]|\z)/m

    # The +Koskinen+ of an unquoted +Koskinen, Mira <…>+.
    #
    # @return [Regexp]
    SURNAME = /\A\s*[\p{L}\p{M}'’.-]+\s*\z/

    # One address a search found.
    #
    # @!attribute [r] address
    #   @return [String] lowercased
    # @!attribute [r] name
    #   @return [String, nil] the display name seen most
    # @!attribute [r] count
    #   @return [Integer] how often it appears
    # @!attribute [r] sent
    #   @return [Integer] how many of those the user sent
    # @!attribute [r] score
    #   @return [Integer] what they are ranked by
    class Contact < Data.define(:address, :name, :count, :sent, :score); end

    # What a search found.
    #
    # @!attribute [r] hits
    #   @return [Array<Contact>] best first, one per address
    # @!attribute [r] more
    #   @return [Boolean] see {#more?}
    class Page < Data.define(:hits, :more)
      # @return [Boolean] whether more matched than +limit+.
      def more? = more
    end

    # @param gloda [Gloda] the mail store whose snapshot this queries.
    # @return [Contacts]
    def initialize(gloda:)
      @gloda = gloda
    end

    # Finds the email addresses of a name (or partial address), drawn
    # from the user's *own correspondence graph* — the decoded author /
    # recipient columns: from the name a user gives to the address a mail
    # needs.
    #
    #   contacts.search(query: 'martin', limit: 5).hits
    #   # => [#<data Contact address="martin@vysny.me", name="Martin Vysny",
    #   #      count=42, sent=12, score=78>, …]
    #
    # +query+ terms match (recall-first OR, token-wise) against the author
    # and recipient columns only, via {Gloda}'s shared FTS5 index, and against
    # those in a +Cc+ or +Bcc+ ({#copied}); every
    # email token in a matching *entry* is extracted {EMAIL_RE
    # bracket-agnostically}, grouped by lower-cased address, and ranked by
    # appearance count with a {SENT_WEIGHT Sent-folder bonus}. Never
    # auto-picks — several people/addresses come back and disambiguation is
    # the caller's job (silently choosing one sends mail to
    # the wrong person). Reverse lookup (address → who?) is
    # the same call with the address as +query+.
    #
    # @param query [String] a name or partial address, e.g. "Jon Snow".
    # @param limit [Integer] max candidates returned.
    # @return [Page] without hits when the query has no alphanumeric terms or
    #   nothing matches.
    # @raise [EmptyIndex] when nothing matches because there is no mail.
    def search(query:, limit:)
      # Composed, as an accent of its own would split the word.
      terms = Utf8.of(query).unicode_normalize(:nfc).scan(/[[:alnum:]]+/)
      return Page.new(hits: [], more: false) if terms.empty?

      needles = terms.map { |term| fold(term) }
      rows, copied = @gloda.with_fresh_db(fts: true) do |db|
        found = db.execute(<<~SQL, [match_expr(terms), SCAN])
          SELECT c.c3author, c.c4recipients, fl.indexingPriority
          FROM fts
          JOIN messages m ON m.id = fts.rowid
          JOIN messagesText_content c ON c.docid = fts.rowid
          LEFT JOIN folderLocations fl ON fl.id = m.folderID
          WHERE fts MATCH ? AND m.deleted = 0
          ORDER BY bm25(fts), m.date DESC
          LIMIT ?
        SQL
        [found, copied(db, needles)]
      end
      found = tally(rows, copied, needles)
      raise EmptyIndex if found.empty? && @gloda.empty?

      Page.new(hits: found.first(limit), more: found.size > limit)
    end

    # Which of +domains+ the user has *sent* mail to: a recipient of a
    # message in a Sent folder, be it in +To+, +Cc+ or +Bcc+. For a warning before
    # the first mail to a domain.
    #
    #   contacts.domains_sent_to(['acme.com', 'paypa1.com'])  # => ['acme.com']
    #
    # Received mail never counts, since an attacker earns that by writing
    # first: a reply to a phishing mail has to warn. Sent mail archived out
    # of the Sent folder doesn't count either, which only adds a warning.
    #
    # @param domains [Array<String>] lowercased bare domains.
    # @return [Array<String>, nil] the subset the user has sent mail to, or
    #   +nil+ when no Sent-folder mail is indexed at all (an account that
    #   keeps no Sent copies), where every recipient would look new.
    # @raise [UnsupportedSchema]
    def domains_sent_to(domains)
      return [] if domains.empty?

      @gloda.with_fresh_db do |db|
        next nil unless db.get_first_value(<<~SQL, [SENT_PRIORITY])
          SELECT 1 FROM messages m JOIN folderLocations fl ON fl.id = m.folderID
          WHERE fl.indexingPriority = ? AND m.deleted = 0 LIMIT 1
        SQL

        domains.select { |domain| sent_to?(db, domain) }
      end
    end

    private

    # @param db [SQLite3::Database]
    # @param domain [String] a lowercased bare domain.
    # @return [Boolean] whether a Sent-folder message has a recipient at
    #   exactly +domain+ (the SQL +instr+ only narrows; +@acme.com+ is also
    #   inside +@acme.com.evil.example+).
    def sent_to?(db, domain)
      cells = db.execute(<<~SQL, [SENT_PRIORITY, "@#{domain}"])
        SELECT c.c4recipients FROM messages m
        JOIN messagesText_content c ON c.docid = m.id
        JOIN folderLocations fl ON fl.id = m.folderID
        WHERE fl.indexingPriority = ? AND m.deleted = 0
          AND instr(lower(c.c4recipients), ?) > 0
      SQL
      in_to = cells.any? do |(cell)|
        Gloda.strip_names(cell).to_s.scan(EMAIL_RE).any? { |email| email.downcase.split('@', 2).last == domain }
      end
      in_to || !db.get_first_value(<<~SQL, ["@#{domain}", "@#{domain}", SENT_PRIORITY]).nil?
        SELECT 1 FROM recipients r
        JOIN messages m ON m.id = r.messageID
        JOIN folderLocations fl ON fl.id = m.folderID
        WHERE substr(r.address, -length(?)) = ? AND fl.indexingPriority = ? AND m.deleted = 0 LIMIT 1
      SQL
    end

    # Who is in a mail but in neither of its columns, so in its +Cc+ or +Bcc+, once per mail:
    #
    #   copied(db, %w[ilse])  # => [["ilse@berg.example", "Ilse Berg", 60]]
    #
    # @param db [SQLite3::Database]
    # @param needles [Array<String>] {#fold}ed query terms, which match as in {#extract},
    #   one of them a whole word, as FTS5 has it for the columns.
    # @return [Array<Array(String, String, Integer)>] address, name (+""+ if none), and
    #   the folder's priority, of the {SCAN} newest.
    def copied(db, needles)
      people = db.execute(<<~SQL).to_h { |id, address, name| [id, [address, name]] }
        SELECT i.id, i.value, p.name FROM identities i LEFT JOIN contacts p ON p.id = i.contactID WHERE i.kind = 'email'
      SQL
      people.select! do |_, (address, name)|
        folded = fold("#{name} #{address}")
        needles.all? { |n| folded.include?(n) } && folded.scan(/[[:alnum:]]+/).intersect?(needles)
      end
      return [] if people.empty?

      rows = db.execute(<<~SQL, [JSON.generate(people.keys), SCAN])
        SELECT r.identityID, c.c4recipients, fl.indexingPriority
        FROM recipients r
        JOIN messages m ON m.id = r.messageID
        JOIN messagesText_content c ON c.docid = m.id
        LEFT JOIN folderLocations fl ON fl.id = m.folderID
        WHERE r.identityID IN (SELECT value FROM json_each(?)) AND m.deleted = 0
        ORDER BY m.date DESC LIMIT ?
      SQL
      rows.filter_map do |id, recipients, priority|
        address, name = people[id]
        next if Gloda.strip_names(recipients).to_s.scan(EMAIL_RE).any? { |email| email.casecmp?(address) }

        [address, name == address ? '' : clean_name(name), priority]
      end
    end

    # FTS5 expression matching any query term, restricted to the author /
    # recipient columns (each term phrase-quoted so punctuation in the name
    # is inert). A partial address like +vysny+ matches the tokenized
    # +martin@vysny.me+ the same way a name does.
    #
    # @param terms [Array<String>]
    # @return [String]
    def match_expr(terms)
      ored = terms.map { |t| %("#{t.gsub('"', '""')}") }.join(' OR ')
      "{c3author c4recipients} : (#{ored})"
    end

    # Group every extracted address across the matched author/recipient
    # cells, tally appearances + Sent-folder appearances, and rank.
    #
    # @param rows [Array<Array>] +[author_cell, recipients_cell, priority]+.
    # @param copied [Array<Array(String, String, Integer)>] {#copied}.
    # @param needles [Array<String>] {#fold}ed query terms, to keep only the
    #   entries that actually match (see {#extract}).
    # @return [Array<Contact>] ranked.
    def tally(rows, copied, needles)
      agg = Hash.new { |h, k| h[k] = { address: k, names: Hash.new(0), count: 0, sent: 0 } }
      found = rows.flat_map do |author, recipients, priority|
        [Gloda.strip_undefined(author), Gloda.strip_names(recipients)].flat_map do |cell|
          extract(cell, needles).map { |address, name| [address, name, priority] }
        end
      end
      (found + copied).each do |address, name, priority|
        rec = agg[address]
        rec[:count] += 1
        rec[:sent] += 1 if priority == SENT_PRIORITY
        rec[:names][name] += 1 unless name.empty?
      end
      agg.values.map { |rec| finalize(rec) }
         .sort_by { |c| [-c.score, -c.count, c.address] }
    end

    # Take a cell's {#entries} and pull the address + a
    # cleaned display name from each entry that matches *all* query terms.
    # The per-entry all-terms filter is why a co-recipient — or my own
    # address on a Sent message, or a mailbox that merely shares a domain
    # token with a full-address query — doesn't pollute the result: FTS
    # matched the *message* (recall, OR of terms), this keeps only the
    # *entry* that matches every term (precision), while still scanning
    # every email token in a kept entry (a cell can hold several matching
    # recipients). Tolerates the real-data noise: missing brackets, quoted
    # nicknames.
    #
    # @param cell [String, nil] without what Gloda adds, but for an author's name.
    # @param needles [Array<String>] {#fold}ed query terms.
    # @return [Array<Array(String, String)>] +[address_downcased, name]+
    #   per email token found (name +""+ when none survives cleaning).
    def extract(cell, needles)
      entries(cell.to_s).flat_map do |entry|
        folded = fold(entry)
        next [] unless needles.all? { |n| folded.include?(n) }

        emails = entry.scan(EMAIL_RE).uniq(&:downcase) # an author's card can have it for a name
        emails.map { |e| [e.downcase, entry_name(entry, emails.first)] }
      end
    end

    # The recipients of a cell, one string each. A comma also stands inside a
    # name, which Gloda quotes or not, by how the sender encoded it
    # (Thunderbird 162), so a surname belongs to the first name and address after it:
    #
    #   entries('"Koskinen, Mira" <mk@x.example>, Novák, Bob <bob@x.example>')
    #   # => ['"Koskinen, Mira" <mk@x.example>', ' Novák, Bob <bob@x.example>']
    #
    # A piece that may be someone else's name goes to nobody, as a person missed
    # is better than a stranger's address: the rest of a name that trails the
    # address before, or a recipient without an address.
    #
    #   entries('mk@x.example Koskinen, Mira, Bob <bob@x.example>')
    #   # => ['mk@x.example Koskinen', ' Bob <bob@x.example>']
    #   entries('Jane Doe, Bob <bob@x.example>')  # => [' Bob <bob@x.example>']
    #
    # @param cell [String]
    # @return [Array<String>] each with an address in it.
    def entries(cell)
      surname = nil
      free = true # whether a surname may stand here
      cell.scan(PIECE).filter_map do |piece, separator|
        before, *, after = piece.split(EMAIL_RE, -1)
        if after
          entry = surname && before.match?(/\p{L}/) ? "#{surname},#{piece}" : piece
          surname = nil
          free = !after.match?(/[[:alnum:]]/)
        else
          surname = (piece if free && separator == ',' && piece.match?(SURNAME))
          free = separator == ';'
        end
        entry
      end
    end

    # Without case and accents, which the FTS5 index ignores too.
    #
    # @param text [String]
    # @return [String]
    def fold(text) = text.scrub.unicode_normalize(:nfd).gsub(/\p{Mn}/, '').downcase(:fold)

    # The display name for an entry: the text *before* the address (the
    # dominant +Name <addr>+ form; the trailing duplicate in a tri-part
    # cell like +Martin Vysny <m@x> Martin Vyšný+ is ignored), falling back
    # to the text *after* it for the bare +m@x Name+ form.
    #
    # @param piece [String] one comma/semicolon-split entry.
    # @param addr [String] the (first) email token in the entry.
    # @return [String] the cleaned name, or +""+ if none survives.
    def entry_name(piece, addr)
      idx = piece.index(addr)
      before = clean_name(piece[0...idx])
      before.empty? ? clean_name(piece[(idx + addr.length)..]) : before
    end

    # @param text [String, nil]
    # @return [String] +text+ with brackets/quotes removed and whitespace
    #   collapsed.
    def clean_name(text)
      text.to_s.gsub(/\\"|[<>"]/, ' ').gsub(/\s+/, ' ').strip
    end

    # Pick the most-seen non-empty display name and compute the final score.
    #
    # @param rec [Hash]
    # @return [Contact]
    def finalize(rec)
      name = rec[:names].max_by { |n, count| [count, n.length] }&.first
      Contact.new(address: rec[:address], name:, count: rec[:count], sent: rec[:sent],
                  score: rec[:count] + (SENT_WEIGHT * rec[:sent]))
    end
  end
end
