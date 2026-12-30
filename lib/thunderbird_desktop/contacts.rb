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
  # ({Gloda::People}). An author or somebody in +To+ is found by the name in the mail, or on
  # the card they had then, if it can be told whose it is, both in the decoded +c3author+ /
  # +c4recipients+ columns. Those lack the +Cc+ and +Bcc+ people, who are found by the one name
  # Gloda has for all their mails.
  # Don't find the others by it: that of a mailing list can be its first poster's,
  # +Jon Snow via Dev+. Never go by +identities+ alone: it holds every author, so a domain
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
    #   @return [String, nil] the display name seen most, or else the one Gloda has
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
    # The +query+ terms match the names and addresses that the mails wrote, the names on
    # cards of the address book ({#written}), and those in a +Cc+ or +Bcc+ ({#copied}).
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
        tally(copied(db, needles).merge(written(db, terms, needles)))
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
      # The IN has SQLite pass over a received mail before it looks for the header, or one to thousands takes seconds.
      !db.get_first_value(<<~SQL, ["@#{domain}", "@#{domain}", SENT_PRIORITY]).nil?
        SELECT 1 FROM recipients WHERE substr(address, -length(?)) = ? AND messageID IN (
          SELECT m.id FROM messages m JOIN folderLocations fl ON fl.id = m.folderID
          WHERE fl.indexingPriority = ? AND m.deleted = 0) LIMIT 1
      SQL
    end

    # The authors and +To+ recipients whose name or address matches, and a mail's only
    # recipient also in +Cc+ or +Bcc+, whose name on a card is known too:
    #
    #   written(db, %w[Mira], %w[mira])  # => { [7, "mira@lumo.example"] => ["Mira", "Mira Koskinen", 60] }
    #
    # @param db [SQLite3::Database]
    # @param terms [Array<String>]
    # @param needles [Array<String>] the {#fold}ed terms.
    # @return [Hash{Array(Integer, String) => Array(String, String, Integer)}] by mail and address
    #   the name in the mail or on their card (+""+ if none), the one Gloda has (likewise), and the
    #   folder's priority, of the {SCAN} best matching mails.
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
      rows.each_with_object({}) do |(id, author, recipients, priority), all|
        people = mails[id]
        found = {}
        if match?(recipients, needles)
          header = people.to_header(recipients)
          found = extract(header, people.to, needles)
          found.update(extract(header.with(text: ''), people.added - people.to, needles)) if people.added.one?
        end
        found.update(extract(people.from_header(author), [people.author].compact, needles)) if match?(author, needles)
        found.each { |address, names| all[[id, address]] = [*names, priority] }
      end
    end

    # Who is in a mail's +Cc+ or +Bcc+ but not in its +To+, once per mail:
    #
    #   copied(db, %w[ilse])  # => { [7, "ilse@berg.example"] => ["", "Ilse Berg", 60] }
    #
    # @param db [SQLite3::Database]
    # @param needles [Array<String>] {#fold}ed query terms, which match as in {#extract},
    #   one of them a whole word, as FTS5 has it for the columns.
    # @return [Hash{Array(Integer, String) => Array(String, String, Integer)}] as {#written}, of the {SCAN} newest.
    def copied(db, needles)
      people = db.execute(<<~SQL).to_h { |id, address, name| [id, [address, name]] }
        SELECT i.id, i.value, p.name FROM identities i LEFT JOIN contacts p ON p.id = i.contactID WHERE i.kind = 'email'
      SQL
      people.select! do |_, (address, name)|
        next unless address?(address, name)

        folded = fold("#{name} #{address}")
        needles.all? { |n| folded.include?(n) } && folded.scan(/[[:alnum:]]+/).intersect?(needles)
      end
      return {} if people.empty?

      # By mail and not by person, or a mail to thousands would be read thousands of times.
      ids = JSON.generate(people.keys)
      rows = db.execute(<<~SQL, [ids, ids, SCAN])
        SELECT DISTINCT h.identityID, fl.indexingPriority, m.id, m.date
        FROM (SELECT DISTINCT messageID FROM messageAttributes WHERE value IN (SELECT value FROM json_each(?)) AND attributeID =
          (SELECT id FROM attributeDefinitions WHERE extensionName = 'built-in' AND name = 'involves')) r
        CROSS JOIN messages m ON m.id = r.messageID
        CROSS JOIN headers h ON h.messageID = m.id
        LEFT JOIN folderLocations fl ON fl.id = m.folderID
        WHERE h.header IN ('cc', 'bcc') AND h.identityID IN (SELECT value FROM json_each(?)) AND m.deleted = 0
          AND NOT EXISTS (
            SELECT 1 FROM headers t WHERE t.messageID = m.id AND t.header = 'to' AND t.identityID = h.identityID)
        ORDER BY m.date DESC LIMIT ?
      SQL
      rows.to_h do |id, priority, mail|
        address, name = people[id]
        [[mail, address], ['', name, priority]]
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
    # @param found [Hash{Array(Integer, String) => Array(String, String, Integer)}] {#written} and {#copied}.
    # @return [Array<Contact>] ranked.
    def tally(found)
      agg = Hash.new { |h, k| h[k] = { address: k, names: Hash.new(0), count: 0, sent: 0 } }
      found.each do |(_, address), (name, gloda_name, priority)|
        rec = agg[address]
        rec[:count] += 1
        rec[:sent] += 1 if priority == SENT_PRIORITY
        rec[:names][name] += 1 unless name.empty?
        rec[:gloda_name] = gloda_name
      end
      agg.values.map { |rec| finalize(rec) }
         .sort_by { |c| [-c.score, -c.count, c.address] }
    end

    # The people of a header who match *all* query terms, by their {#entries entry} in it, or
    # their address, and the name on their card.
    # FTS matched the *message* by any term; going by the person keeps out a
    # co-recipient, the user's own address on a Sent message, and a mailbox that merely
    # shares a domain token with a full-address query. Tolerates the real-data noise:
    # missing brackets, quoted nicknames.
    #
    # @param header [Gloda::People::Header]
    # @param people [Array<Gloda::People::Person>] who is in it; any other address there is
    #   a part of a name.
    # @param needles [Array<String>] {#fold}ed query terms.
    # @return [Hash{String => Array(String, String)}] the names, as in {#written}, by address.
    def extract(header, people, needles)
      cards = header.cards
      matches = ->(text, person) { match?((card = cards[person.address]) ? "#{text} #{card}" : text, needles) }
      # Not all of them have an entry: Gloda reads an address from <mailto:bob@x.example> too.
      found = people.select { |person| matches[person.address, person] && address?(person.address, person.name) }
                    .to_h { |person| [person.address, ['', person]] }
      by_address = nil
      entries(header.text.to_s).each do |entry|
        written = match?(entry, needles)
        next unless written || cards.any?

        by_address ||= people.to_h { |person| [Gloda::People.plain(person.address), person] }
        emails = entry.scan(EMAIL_RE)
        emails.each do |email|
          person = by_address[Gloda::People.plain(email)]
          next unless person && (written || matches[entry, person])

          found[email.downcase] = [written ? entry_name(entry, emails.first) : '', person]
        end
      end
      found.transform_values do |name, person|
        [name.empty? ? own_name(cards[person.address], person.address) : name,
         person.name == person.address ? '' : person.name]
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

    # Pick the most-seen non-empty display name, or else Gloda's, and compute the final score.
    #
    # @param rec [Hash]
    # @return [Contact]
    def finalize(rec)
      name = rec[:names].max_by { |n, count| [count, n.length] }&.first
      name ||= own_name(rec[:gloda_name], rec[:address]).then { _1 unless _1.empty? }
      Contact.new(address: rec[:address], name:, count: rec[:count], sent: rec[:sent],
                  score: rec[:count] + (SENT_WEIGHT * rec[:sent]))
    end
  end
end
