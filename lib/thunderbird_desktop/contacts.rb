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
  # An address counts only in a mail whose people, by Gloda's own rows, include it
  # ({Gloda::People}). They have one name for all their mails, and {Gloda}'s +recipients+
  # view finds them by it. The decoded +c3author+ / +c4recipients+ columns only add the
  # names as each mail wrote them. Never go by +identities+ alone: it holds every
  # author, so a domain that only ever wrote to the user would count as known.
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
    #   @return [Integer] in how many mails it appears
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
    # The +query+ terms match the names and addresses that the mails wrote ({#written}),
    # and the recipients by the name Gloda has for them, their card's for one ({#listed}).
    # The addresses are ranked by appearance count with a {SENT_WEIGHT Sent-folder bonus}. Never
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
      found = @gloda.with_fresh_db(fts: true) do |db|
        # The name that the mail itself has goes first.
        tally(listed(db, needles).merge(written(db, terms, needles)))
      end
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
    # @return [Boolean] whether a Sent-folder message has a recipient at exactly +domain+.
    def sent_to?(db, domain)
      !db.get_first_value(<<~SQL, ["@#{domain}", "@#{domain}", SENT_PRIORITY]).nil?
        SELECT 1 FROM recipients r
        JOIN messages m ON m.id = r.messageID
        JOIN folderLocations fl ON fl.id = m.folderID
        WHERE substr(r.address, -length(?)) = ? AND fl.indexingPriority = ? AND m.deleted = 0 LIMIT 1
      SQL
    end

    # The authors and +To+ recipients whose name or address, as a mail wrote it, matches.
    #
    #   written(db, %w[Mira], %w[mira])  # => { [7, "mira@lumo.example"] => ["Mira", 60] }
    #
    # @param db [SQLite3::Database]
    # @param terms [Array<String>]
    # @param needles [Array<String>] the {#fold}ed terms.
    # @return [Hash{Array(Integer, String) => Array(String, Integer)}] name (+""+ if none) and the
    #   folder's priority by mail and address, of the {SCAN} best matching mails.
    def written(db, terms, needles)
      rows = db.execute(<<~SQL, [match_expr(terms), SCAN])
        SELECT m.id, c.c3author, c.c4recipients, fl.indexingPriority
        FROM fts
        JOIN messages m ON m.id = fts.rowid
        JOIN messagesText_content c ON c.docid = fts.rowid
        LEFT JOIN folderLocations fl ON fl.id = m.folderID
        WHERE fts MATCH ? AND m.deleted = 0
        ORDER BY bm25(fts), m.date DESC
        LIMIT ?
      SQL
      mails = Gloda::People.of(db, rows.map(&:first))
      rows.each_with_object({}) do |(id, author, recipients, priority), found|
        people = mails[id]
        matched = []
        matched += extract(people.to_header(recipients), people.to, needles) if match?(recipients, needles)
        if people.author && match?(author, needles)
          header, card = people.author_texts(author)
          matched += extract(header, [people.author], needles, card:)
        end
        matched.each { |address, name| found[[id, address]] = [name, priority] }
      end
    end

    # The recipients, be it in +To+, +Cc+ or +Bcc+, whose name in Gloda's rows or address matches.
    #
    #   listed(db, %w[ilse])  # => { [7, "ilse@berg.example"] => ["Ilse Berg", 60] }
    #
    # @param db [SQLite3::Database]
    # @param needles [Array<String>] {#fold}ed query terms, which match as in {#extract},
    #   one of them a whole word, as FTS5 has it for the columns.
    # @return [Hash{Array(Integer, String) => Array(String, Integer)}] as {#written}, of the {SCAN} newest.
    def listed(db, needles)
      people = db.execute(<<~SQL).to_h { |id, address, name| [id, [address, name]] }
        SELECT i.id, i.value, p.name FROM identities i LEFT JOIN contacts p ON p.id = i.contactID WHERE i.kind = 'email'
      SQL
      people.select! do |_, (address, name)|
        next unless address?(address, name)

        folded = fold("#{name} #{address}")
        needles.all? { |n| folded.include?(n) } && folded.scan(/[[:alnum:]]+/).intersect?(needles)
      end
      return {} if people.empty?

      rows = db.execute(<<~SQL, [JSON.generate(people.keys), SCAN])
        SELECT r.messageID, r.identityID, fl.indexingPriority
        FROM recipients r
        JOIN messages m ON m.id = r.messageID
        LEFT JOIN folderLocations fl ON fl.id = m.folderID
        WHERE r.identityID IN (SELECT value FROM json_each(?)) AND m.deleted = 0
        ORDER BY m.date DESC LIMIT ?
      SQL
      rows.to_h do |mail, id, priority|
        address, name = people[id]
        [[mail, address], [own_name(name, address), priority]]
      end
    end

    # Whether a mail can be sent to what Gloda has for an address. Of a broken header it has the
    # +Recipients+ of +To: Recipients+, +info@acme.example acme+, or +"bob bob"@x.example+ of
    # +Bob bob@x.example+, and one outside ASCII may be garbled ({Gloda::People.plain}).
    #
    # @param address [String]
    # @param name [String, nil]
    # @return [Boolean]
    def address?(address, name)
      address.match?(/\A[^\uFFFD]*@[^\s@\uFFFD]+\z/) && !(name == address && address.match?(/\s/))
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

    # Tally each address's appearances + Sent-folder appearances, and rank.
    #
    # @param found [Hash{Array(Integer, String) => Array(String, Integer)}] {#written} and {#listed}.
    # @return [Array<Contact>] ranked.
    def tally(found)
      agg = Hash.new { |h, k| h[k] = { address: k, names: Hash.new(0), count: 0, sent: 0 } }
      found.each do |(_, address), (name, priority)|
        rec = agg[address]
        rec[:count] += 1
        rec[:sent] += 1 if priority == SENT_PRIORITY
        rec[:names][name] += 1 unless name.empty?
      end
      agg.values.map { |rec| finalize(rec) }
         .sort_by { |c| [-c.score, -c.count, c.address] }
    end

    # The people whose {#entries entry} in a header matches *all* query terms.
    # FTS matched the *message* by any term; going by the entry keeps out a
    # co-recipient, the user's own address on a Sent message, and a mailbox that merely
    # shares a domain token with a full-address query. Tolerates the real-data noise:
    # missing brackets, quoted nicknames.
    #
    # @param header [String]
    # @param people [Array<Gloda::People::Person>] who is in it; any other address there is
    #   a part of a name.
    # @param needles [Array<String>] {#fold}ed query terms.
    # @param card [String] the name in the address book, if +people+ is an author.
    # @return [Array<Array(String, String)>] +[address, name]+, the name as {#written}.
    def extract(header, people, needles, card: '')
      people = people.to_h { |person| [Gloda::People.plain(person.address), person] }
      entries(header).flat_map do |entry|
        next [] unless match?("#{entry} #{card}", needles)

        emails = entry.scan(EMAIL_RE)
        emails.map(&:downcase).uniq.filter_map do |address|
          next unless (person = people[Gloda::People.plain(address)])

          names = [entry_name(entry, emails.first), *[card, person.name].map { own_name(_1, person.address) }]
          [address, names.find { |name| !name.empty? } || '']
        end
      end
    end

    # @param text [String, nil]
    # @param needles [Array<String>] {#fold}ed query terms.
    # @return [Boolean] whether all of them are in it.
    def match?(text, needles)
      folded = fold(text.to_s)
      needles.all? { |needle| folded.include?(needle) }
    end

    # @param name [String, nil]
    # @param address [String]
    # @return [String] +name+, or +""+ if it is just the address.
    def own_name(name, address) = name == address ? '' : clean_name(name)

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
    def fold(text)
      return text.downcase if text.ascii_only? # as below, but fast

      text.scrub.unicode_normalize(:nfd).gsub(/\p{Mn}/, '').downcase(:fold)
    end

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
