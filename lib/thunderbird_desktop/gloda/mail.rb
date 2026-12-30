# frozen_string_literal: true

require 'json'

module ThunderbirdDesktop
  class Gloda
    # Mail search + read over the {Gloda} index service — the mail half of the
    # corpus (its people counterpart is {Gloda::Contacts}).
    #
    #   mail = Gloda::Mail.new(gloda: gloda)
    #   hit  = mail.search(query: 'invoice', limit: 10).first  # ranked, deduped
    #   mail.read(hit.id).body                                 # full decoded body
    #
    # {Mailbox} is the one to use: it looks a folder up by its name and says
    # what a search left out.
    #
    # It owns no resources: it queries {Gloda}'s live snapshot through
    # {Gloda#with_fresh_db} (so a rebuild under it is transparent), and there
    # is nothing to close — the {Gloda} it holds is closed by its own owner.
    #
    # == Gmail dedup
    #
    # Gmail exposes each label as an IMAP folder, so a message with N labels
    # yields N Gloda rows (+[Gmail]/All Mail+ alone duplicates nearly
    # everything). {#search} over-fetches and dedups by +headerMessageID+
    # (falling back to a +gloda:<id>+ handle when absent) *before* the top-N
    # cap, so duplicates can't eat result slots.
    #
    # A deduped hit keeps its best copy's rank but shows a copy whose body
    # Gloda saw, when the over-fetch holds one. All Mail is often synced
    # headers-only, and a headers-only copy outranks its downloaded twin on
    # a subject match (bm25 favours the shorter document), so without this
    # the hit would name All Mail and carry an empty snippet.
    class Mail
      # @return [Integer] over-fetch multiple before dedup+cap (so Gmail
      #   label duplicates don't shrink recall).
      OVERFETCH = 4

      # @return [Integer] absolute floor on the pre-dedup fetch.
      MIN_FETCH = 40

      # @return [Integer] +folderLocations.indexingPriority+ of a folder Gloda
      #   skips (its +kIndexingNeverPriority+).
      NEVER_INDEXED = -1

      # @return [String] the +folderLocations+ rows that count: a renamed folder
      #   leaves its older one behind, under the same URI and with its old priority.
      CURRENT_FOLDERS = 'id IN (SELECT max(id) FROM folderLocations GROUP BY folderURI)'

      # One search result.
      #
      # @!attribute [r] id
      #   @return [String] what {#read} takes: the +Message-ID+ without its angle
      #     brackets, or +"gloda:7"+ for a message that has none, or one that
      #     looks like this and would open another message.
      # @!attribute [r] date
      #   @return [Time, nil]
      # @!attribute [r] from
      #   @return [String, nil] the author, name and address
      # @!attribute [r] to
      #   @return [String, nil] every recipient, Cc included
      # @!attribute [r] subject
      #   @return [String, nil] without its +Re:+, which Gloda drops
      # @!attribute [r] folder
      #   @return [String, nil] {MailFolder.path_of} the folder
      # @!attribute [r] snippet
      #   @return [String] empty for a message Thunderbird has only the headers of
      class Hit < Data.define(:id, :date, :from, :to, :subject, :folder, :snippet); end

      # One message in full.
      #
      # @!attribute [r] id
      #   @return [String] {Hit#id}
      # @!attribute [r] date
      #   @return [Time, nil]
      # @!attribute [r] from
      #   @return [String, nil] {Hit#from}
      # @!attribute [r] to
      #   @return [String, nil] {Hit#to}
      # @!attribute [r] subject
      #   @return [String, nil] {Hit#subject}
      # @!attribute [r] folder
      #   @return [String, nil] {Hit#folder}
      # @!attribute [r] folder_uris
      #   @return [Array<String>] the +folderURI+ of every folder holding a copy,
      #     +folder+'s own first; Gmail fans one message out over its labels
      # @!attribute [r] attachments
      #   @return [Array<Gloda::Attachment>] in the order {Mailbox#attachment} numbers
      #     them; empty means "none" only when {#downloaded?}
      # @!attribute [r] body
      #   @return [String] decoded to plain text, cut by Gloda at {PART_CAP} a part
      # @!attribute [r] downloaded
      #   @return [Boolean] see {#downloaded?}
      class Message < Data.define(:id, :date, :from, :to, :subject, :folder, :folder_uris, :attachments, :body,
                                  :downloaded)
        # Whether Gloda saw the body. It parses the MIME only for a message in a
        # local folder or one whose IMAP body is offline; any other it indexes
        # from headers alone, leaving body and attachment names NULL, where a
        # parsed message without them has an empty string (+IndexMsg.sys.mjs+,
        # Thunderbird 159).
        #
        # @return [Boolean]
        def downloaded? = downloaded

        # @return [Boolean] whether the original has a +Message-ID+, by which
        #   its stored copy is found and a reply names it.
        def message_id? = !id.start_with?('gloda:')
      end

      # A +folderLocations+ row as Gloda stores it.
      #
      # @!attribute [r] uri
      #   @return [String] its +folderURI+
      # @!attribute [r] name
      #   @return [String] possibly outdated, see {MailFolder}
      # @!attribute [r] priority
      #   @return [Integer] its +indexingPriority+
      # @!attribute [r] messages
      #   @return [Integer] how many a search can return
      class FolderRow < Data.define(:uri, :name, :priority, :messages); end

      # What the index holds.
      #
      # @!attribute [r] messages
      #   @return [Integer] those a search can return, copies counted one by one
      # @!attribute [r] downloaded
      #   @return [Integer] how many of them Gloda saw the body of
      # @!attribute [r] folders
      #   @return [Integer]
      # @!attribute [r] never_indexed
      #   @return [Integer] how many of the folders Gloda skips
      # @!attribute [r] newest
      #   @return [Time, nil] the latest message's date
      class Stats < Data.define(:messages, :downloaded, :folders, :never_indexed, :newest); end

      # @param gloda [Gloda] the index service whose snapshot this queries.
      # @return [Mail]
      def initialize(gloda:)
        @gloda = gloda
      end

      # {Gloda#on_one_copy}, for several of these queries.
      #
      # @yieldreturn [Object]
      # @return [Object] the block's value.
      def on_one_copy(&) = @gloda.on_one_copy(&)

      # Ranked, deduped mail search. +query+ is matched as an OR of terms
      # over all decoded columns (recall-first); +bm25+ ranks, recency
      # breaks ties. Structured filters are exact predicates applied
      # alongside. An empty query degrades to a filter-only, date-ordered
      # listing.
      #
      # @param query [String] free text over body/subject/author/recipients/
      #   attachment-names.
      # @param limit [Integer] max hits after dedup.
      # @param from [String, nil] substring match on the author, in any case;
      #   no character is a wildcard.
      # @param to [String, nil] the same on the recipients.
      # @param subject [String, nil] the same on the subject.
      # @param after [Time, nil] only messages on/after this instant.
      # @param before [Time, nil] only messages on/before this instant.
      # @param folder_uris [Array<String>, nil] only messages in one of these
      #   +folderURI+s; {MailFolder} turns a name into them.
      # @return [Array<Hit>] best first, deduped.
      def search(query:, limit:, from: nil, to: nil, subject: nil,
                 after: nil, before: nil, folder_uris: nil)
        fetch = [limit * OVERFETCH, MIN_FETCH].max
        listing = query.to_s.strip.empty?
        rows = @gloda.with_fresh_db(fts: !listing) do |db|
          if listing
            filter_only(db, from:, to:, subject:, after:, before:, folder_uris:, fetch:)
          else
            fts_search(db, query:, from:, to:, subject:, after:, before:, folder_uris:, fetch:)
          end
        end
        dedup(rows).first(limit)
      end

      # Full decoded body + headers + attachments for one message; of its
      # copies, one Gloda saw the body of.
      #
      # @param id [String] a {Hit}'s.
      # @return [Message, nil] +nil+ if not found.
      # @raise [UnsupportedSchema] also on an +attachmentInfos+ entry of a shape
      #   Gloda never wrote.
      def read(id)
        gloda_id = id.to_s[/\Agloda:(\d+)\z/, 1]
        where, bind = gloda_id ? ['m.id = ?', gloda_id.to_i] : ['m.headerMessageID = ?', id]
        row, attr_id, uris = @gloda.with_fresh_db do |db|
          row = db.execute(<<~SQL, [bind]).first
            SELECT m.id, m.headerMessageID, m.date,
                   c.c0body, c.c1subject, c.c3author, c.c4recipients,
                   fl.folderURI, m.jsonAttributes, c.c2attachmentNames IS NOT NULL
            FROM messages m
            JOIN messagesText_content c ON c.docid = m.id
            LEFT JOIN folderLocations fl ON fl.id = m.folderID
            WHERE #{where} AND m.deleted = 0
            ORDER BY c.c2attachmentNames IS NULL, m.date DESC
            LIMIT 1
          SQL
          next unless row

          # Attribute ids are assigned per profile at Gloda's creation, so
          # look this one up by name rather than hardcoding the 51 seen live.
          attr_id = db.get_first_value(
            "SELECT id FROM attributeDefinitions WHERE extensionName = 'built-in' AND name = 'attachmentInfos'"
          )
          header_msgid = row[1]
          uris = if header_msgid.to_s.empty?
                   []
                 else
                   db.execute(<<~SQL, [header_msgid]).flatten
                     SELECT fl.folderURI FROM messages m JOIN folderLocations fl ON fl.id = m.folderID
                     WHERE m.headerMessageID = ? AND m.deleted = 0
                   SQL
                 end
          [row, attr_id, uris]
        end
        return nil unless row

        row_id, header_msgid, date_us, body, subject, author, recipients, folder_uri, json, downloaded = row
        Message.new(
          id: handle(header_msgid, row_id), date: to_time(date_us), from: Gloda.strip_undefined(author),
          to: Gloda.strip_undefined(recipients), subject:, folder: MailFolder.path_of(folder_uri),
          folder_uris: [folder_uri, *uris].compact.uniq, attachments: attachments(json, attr_id), body: body.to_s,
          downloaded: downloaded == 1
        )
      end

      # The folders whose mail {#search} can't return, because Thunderbird
      # keeps them out of Gloda: Trash and Junk by default, and any folder the
      # user took out in its Properties.
      #
      # @return [Array<String>] their +folderURI+s.
      def never_indexed_folder_uris
        @gloda.with_fresh_db do |db|
          db.execute(<<~SQL, [NEVER_INDEXED]).flatten
            SELECT folderURI FROM folderLocations WHERE indexingPriority = ? AND #{CURRENT_FOLDERS} ORDER BY id
          SQL
        end
      end

      # Gloda's folders as it stores them; {MailFolder.all} makes sense of them.
      #
      # @return [Array<FolderRow>] in the order they were first indexed.
      def folders
        @gloda.with_fresh_db do |db|
          db.execute(<<~SQL).map { |uri, name, priority, messages| FolderRow.new(uri:, name:, priority:, messages:) }
            SELECT fl.folderURI, fl.name, fl.indexingPriority, count(c.docid)
            FROM folderLocations fl
            LEFT JOIN messages m ON m.folderID = fl.id AND m.deleted = 0
            LEFT JOIN messagesText_content c ON c.docid = m.id
            GROUP BY fl.id ORDER BY fl.id
          SQL
        end
      end

      # @return [Stats]
      def stats
        @gloda.with_fresh_db do |db|
          messages, downloaded, newest = db.execute(<<~SQL).first
            SELECT count(*), count(c.c2attachmentNames), max(m.date)
            FROM messages m JOIN messagesText_content c ON c.docid = m.id
            WHERE m.deleted = 0
          SQL
          folders, never_indexed = db.execute(<<~SQL, [NEVER_INDEXED]).first
            SELECT count(*), count(CASE WHEN indexingPriority = ? THEN 1 END) FROM folderLocations
            WHERE #{CURRENT_FOLDERS}
          SQL
          Stats.new(messages:, downloaded:, folders:, never_indexed:, newest: to_time(newest))
        end
      end

      private

      # @param json [String, nil] +messages.jsonAttributes+.
      # @param attr_id [Integer, nil] the +attachmentInfos+ attribute id.
      # @return [Array<Gloda::Attachment>] in Gloda's order — the order the listing
      #   numbers them, so the reader resolves the same index.
      # @raise [UnsupportedSchema]
      def attachments(json, attr_id)
        return [] if json.nil? || attr_id.nil?

        (JSON.parse(json)[attr_id.to_s] || []).map { |entry| Attachment.from_gloda(entry) }
      rescue NoMatchingPatternError, JSON::ParserError
        # Without the error's message, which quotes the mail.
        raise UnsupportedSchema.new('mail index', 'unknown attachment data')
      end

      # @param db [SQLite3::Database]
      # @param query [String]
      # @param from [String, nil] this and the rest as {#search}.
      # @param to [String, nil]
      # @param subject [String, nil]
      # @param after [Time, nil]
      # @param before [Time, nil]
      # @param folder_uris [Array<String>, nil]
      # @param fetch [Integer] max rows.
      # @return [Array<Array>] raw result rows (see {#row_to_hit} for shape).
      def fts_search(db, query:, from:, to:, subject:, after:, before:, folder_uris:, fetch:)
        clauses = ['fts MATCH ?', 'm.deleted = 0']
        binds = [match_expr(query)]
        append_filters(clauses, binds, from:, to:, subject:, after:, before:, folder_uris:)
        db.execute(<<~SQL, binds + [fetch])
          SELECT m.headerMessageID, m.id, m.date, c.c1subject, c.c3author, c.c4recipients,
                 fl.folderURI, snippet(fts, 0, '', '', ' … ', 12), c.c2attachmentNames IS NOT NULL
          FROM fts
          JOIN messages m ON m.id = fts.rowid
          JOIN messagesText_content c ON c.docid = fts.rowid
          LEFT JOIN folderLocations fl ON fl.id = m.folderID
          WHERE #{clauses.join(' AND ')}
          ORDER BY bm25(fts), m.date DESC
          LIMIT ?
        SQL
      end

      # @param db [SQLite3::Database]
      # @param from [String, nil] this and the rest as {#search}.
      # @param to [String, nil]
      # @param subject [String, nil]
      # @param after [Time, nil]
      # @param before [Time, nil]
      # @param folder_uris [Array<String>, nil]
      # @param fetch [Integer] max rows.
      # @return [Array<Array>] raw result rows, date-ordered.
      def filter_only(db, from:, to:, subject:, after:, before:, folder_uris:, fetch:)
        clauses = ['m.deleted = 0']
        binds = []
        append_filters(clauses, binds, from:, to:, subject:, after:, before:, folder_uris:)
        db.execute(<<~SQL, binds + [fetch])
          SELECT m.headerMessageID, m.id, m.date, c.c1subject, c.c3author, c.c4recipients,
                 fl.folderURI, substr(c.c0body, 1, 180), c.c2attachmentNames IS NOT NULL
          FROM messages m
          JOIN messagesText_content c ON c.docid = m.id
          LEFT JOIN folderLocations fl ON fl.id = m.folderID
          WHERE #{clauses.join(' AND ')}
          ORDER BY m.date DESC
          LIMIT ?
        SQL
      end

      # Append the shared structured predicates (mutates +clauses+/+binds+).
      #
      # @param clauses [Array<String>]
      # @param binds [Array<String, Integer>]
      # @param from [String, nil] this and the rest as {#search}.
      # @param to [String, nil]
      # @param subject [String, nil]
      # @param after [Time, nil]
      # @param before [Time, nil]
      # @param folder_uris [Array<String>, nil]
      # @return [void]
      def append_filters(clauses, binds, from:, to:, subject:, after:, before:, folder_uris:)
        add_substring(clauses, binds, 'c.c3author', from)
        add_substring(clauses, binds, 'c.c4recipients', to)
        add_substring(clauses, binds, 'c.c1subject', subject)
        if after
          clauses << 'm.date >= ?'
          binds << to_prtime(after)
        end
        if before
          clauses << 'm.date <= ?'
          binds << to_prtime(before)
        end
        return unless folder_uris

        clauses << "fl.folderURI IN (#{(['?'] * folder_uris.size).join(', ')})"
        binds.concat(folder_uris)
      end

      # @param clauses [Array<String>]
      # @param binds [Array<String, Integer>]
      # @param column [String]
      # @param needle [String, nil]
      # @return [void]
      def add_substring(clauses, binds, column, needle)
        return if needle.nil? || needle.to_s.empty?

        clauses << "instr(casefold(#{column}), ?) > 0"
        binds << Gloda.casefold(needle.to_s)
      end

      # Build the FTS5 MATCH expression: OR of the query's terms, each
      # phrase-quoted (internal +"+ doubled) so FTS5 syntax in user input is
      # inert. OR maximizes recall; bm25 does the ranking.
      #
      # @param query [String]
      # @return [String]
      def match_expr(query)
        terms = query.to_s.scan(/[[:alnum:]]+/)
        return '""' if terms.empty?

        terms.map { |t| %("#{t.gsub('"', '""')}") }.join(' OR ')
      end

      # @param rows [Array<Array>] raw rows.
      # @return [Array<Hit>] deduped by id, in the order
      #   each id first appears; a hit is its first downloaded copy, or
      #   its first copy when none is.
      def dedup(rows)
        seen = {}
        rows.each do |row|
          downloaded = row.last == 1
          hit = row_to_hit(row)
          kept = seen[hit.id]
          seen[hit.id] = [hit, downloaded] if kept.nil? || (downloaded && !kept.last)
        end
        seen.values.map(&:first)
      end

      # @param row [Array] +[headerMessageID, id, date_us, subject, author,
      #   recipients, folder_uri, snippet, downloaded]+
      # @return [Hit]
      def row_to_hit(row)
        header_msgid, row_id, date_us, subject, author, recipients, folder_uri, snippet, = row
        Hit.new(id: handle(header_msgid, row_id), date: to_time(date_us), from: Gloda.strip_undefined(author),
                to: Gloda.strip_undefined(recipients), subject:, folder: MailFolder.path_of(folder_uri),
                snippet: snippet.to_s.strip)
      end

      # @param header_msgid [String, nil] the +Message-ID+.
      # @param row_id [Integer] +messages.id+.
      # @return [String] a {Hit}'s +id+.
      def handle(header_msgid, row_id)
        header_msgid.to_s.empty? || header_msgid.start_with?('gloda:') ? "gloda:#{row_id}" : header_msgid
      end

      # @param prtime_us [Integer, nil] PRTime microseconds since epoch.
      # @return [Time, nil]
      def to_time(prtime_us)
        return nil if prtime_us.nil? || prtime_us.zero?

        Time.at(prtime_us / 1_000_000)
      end

      # @param time [Time]
      # @return [Integer] PRTime microseconds.
      def to_prtime(time) = (time.to_i * 1_000_000)
    end
  end
end
