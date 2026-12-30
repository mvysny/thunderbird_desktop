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
    #   frequency in {#search} — bounds work on a very common name or a short
    #   start of one ({#candidates}). Counts are then too low, and somebody the user
    #   has mailed may rank as if they hadn't.
    SCAN = 2000

    # @return [Integer] extra weight a Sent-folder appearance adds over a
    #   received one. "I have *mailed* this person" is the strongest
    #   real-contact signal, and a spoofer is never in your Sent.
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
    #   @return [Integer] what they are ranked by, among those with a {#sent} or those without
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
    # Each word of the +query+ must be the start of one in the person's name or address, case and
    # accents aside: +mar vys+ and +martin@vys+ find him too, +artin+ doesn't. The names are those that the
    # mails wrote, those on cards of the address book ({#written}), and those in a +Cc+ or +Bcc+ ({#copied}).
    # Whom the user has sent mail to comes before anybody who only wrote to them, however often; within
    # both, the rank is by appearance count with a {SENT_WEIGHT Sent-folder bonus}. Never
    # auto-picks — several people/addresses come back and disambiguation is
    # the caller's job (silently choosing one sends mail to
    # the wrong person). Reverse lookup (address → who?) is
    # the same call with the address as +query+.
    #
    # @param query [String] a name or address, or the start of one, e.g. "Jon Snow" or "jon@ac".
    # @param limit [Integer] max candidates returned.
    # @return [Page] without hits when the query has no alphanumeric terms or
    #   nothing matches.
    # @raise [EmptyIndex] when nothing matches because there is no mail.
    def search(query:, limit:)
      # Composed, as an accent of its own would split the word.
      query = Utf8.of(query).unicode_normalize(:nfc)
      # Folded before it is split, as the names are: हिन्दी is two words with its marks and one without.
      terms, words = [query, fold(query)].map { |text| text.scan(/[[:alnum:]]+/).uniq }
      return Page.new(hits: [], more: false) if terms.empty? || words.empty?

      needles = words.map { |word| /(?<![[:alnum:]])#{word}/ }
      found = @gloda.with_fresh_db(fts: true) do |db|
        known = known(db, needles)
        tally(copied(db, known, needles).merge(written(db, terms, known, needles)))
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
    #   written(db, %w[Mira], known, needles)  # => { [7, "mira@lumo.example"] => ["Mira", "Mira Koskinen", 60] }
    #
    # @param db [SQLite3::Database]
    # @param terms [Array<String>]
    # @param known [Hash{Integer => Array(String, String)}] {#known}.
    # @param needles [Array<Regexp>] each finds the start of a {#fold}ed word.
    # @return [Hash{Array(Integer, String) => Array(String, String, Integer)}] by mail and address
    #   the name in the mail or on their card (+""+ if none), the one Gloda has (likewise), and the
    #   folder's priority, of the first {SCAN} {#candidates} that match, and one more for each {#known} person.
    def written(db, terms, known, needles)
      rows = db.execute(<<~SQL, [JSON.generate(candidates(db, terms, known))])
        SELECT m.id, c.c3author, c.c4recipients, fl.indexingPriority
        FROM json_each(?) j
        CROSS JOIN messages m ON m.id = j.value
        JOIN messagesText_content c ON c.docid = m.id
        LEFT JOIN folderLocations fl ON fl.id = m.folderID
      SQL
      rows = rows.filter_map do |id, author, recipients, priority|
        author = nil unless match?(author, needles)
        recipients = nil unless match?(recipients, needles)
        [id, author, recipients, priority] if author || recipients
      end.first(SCAN + [known.size, SCAN].min)
      mails = Gloda::People.of(db, rows.map(&:first))
      rows.each_with_object({}) do |(id, author, recipients, priority), all|
        people = mails[id]
        found = {}
        if recipients
          header = people.to_header(recipients)
          found = extract(header, people.to, needles)
          found.update(extract(header.with(text: ''), people.added - people.to, needles)) if people.added.one?
        end
        found.update(extract(people.from_header(author), [people.author].compact, needles)) if author
        found.each { |address, names| all[[id, address]] = [*names, priority] }
      end
    end

    # The mails to look for people in: the newest of each {#known} person, the {SCAN} best that have any
    # of the terms as a whole word, and the {SCAN} best that have words starting with each of them.
    #
    # The first are for the +Margaret+ that a +mar+ wouldn't find if the user is a +Martin+, who is in
    # every mail. The second are for the +Jon+ that more mails to a +Jonathan+ would push out, and for a
    # word that FTS5 has otherwise than {#fold}: of +Nguyễn Văn+ it finds only the +van+.
    #
    # @param db [SQLite3::Database]
    # @param terms [Array<String>]
    # @param known [Hash{Integer => Array(String, String)}]
    # @return [Array<Integer>] ids of +messages+, those that must not be left out first.
    def candidates(db, terms, known)
      words = terms.map { |term| %("#{term}") }
      starts = words.map { |word| "#{word}*" }.join(' AND ')
      ids = ["{c3author c4recipients} : (#{words.join(' OR ')})",
             "{c3author} : (#{starts}) OR {c4recipients} : (#{starts})"].flat_map do |match|
        db.execute(<<~SQL, [match, SCAN])
          SELECT m.id FROM fts JOIN messages m ON m.id = fts.rowid
          WHERE fts MATCH ? AND m.deleted = 0 ORDER BY bm25(fts), m.date DESC LIMIT ?
        SQL
      end
      newest = db.execute(<<~SQL, [JSON.generate(known.keys.first(SCAN))])
        SELECT (SELECT a.messageID FROM messageAttributes a JOIN messages m ON m.id = a.messageID
                WHERE a.value = j.value AND m.deleted = 0 AND a.attributeID =
                  (SELECT id FROM attributeDefinitions WHERE extensionName = 'built-in' AND name = 'involves')
                ORDER BY a.messageID DESC LIMIT 1) FROM json_each(?) j
      SQL
      (newest + ids).flatten.compact.uniq
    end

    # Everybody whose address or the name that Gloda has matches:
    #
    #   known(db, [/(?<![[:alnum:]])ils/])  # => { 4 => ["ilse@berg.example", "Ilse Berg"] }
    #
    # @param db [SQLite3::Database]
    # @param needles [Array<Regexp>]
    # @return [Hash{Integer => Array(String, String)}] address and name by +identities.id+.
    def known(db, needles)
      people = db.execute(<<~SQL).to_h { |id, address, name| [id, [address, name]] }
        SELECT i.id, i.value, p.name FROM identities i LEFT JOIN contacts p ON p.id = i.contactID WHERE i.kind = 'email'
      SQL
      people.select { |_, (address, name)| match?("#{name} #{address}", needles) && address?(address, name) }
    end

    # Who is in a mail's +Cc+ or +Bcc+ but not in its +To+, once per mail:
    #
    #   copied(db, { 4 => ["ilse@berg.example", "Ilse Berg"] }, needles)
    #   # => { [7, "ilse@berg.example"] => ["", "Ilse Berg", 60] }
    #
    # @param db [SQLite3::Database]
    # @param known [Hash{Integer => Array(String, String)}] {#known}.
    # @param needles [Array<Regexp>]
    # @return [Hash{Array(Integer, String) => Array(String, String, Integer)}] as {#written}, of {SCAN} people
    #   and mails: the newest mail of each person first, a person with a whole word of the query before others.
    def copied(db, known, needles)
      return {} if known.empty?

      whole = needles.map { |start| /#{start}(?![[:alnum:]])/ }
      whole = known.select { |_, (address, name)| fold("#{name} #{address}").match?(Regexp.union(whole)) }
      # By mail and not by person, or a mail to thousands would be read thousands of times.
      ids = JSON.generate(known.keys)
      rows = db.execute(<<~SQL, [ids, ids, JSON.generate(whole.keys), SCAN])
        SELECT h.identityID, fl.indexingPriority, m.id
        FROM (SELECT DISTINCT messageID FROM messageAttributes WHERE value IN (SELECT value FROM json_each(?)) AND attributeID =
          (SELECT id FROM attributeDefinitions WHERE extensionName = 'built-in' AND name = 'involves')) r
        CROSS JOIN messages m ON m.id = r.messageID
        CROSS JOIN headers h ON h.messageID = m.id
        LEFT JOIN folderLocations fl ON fl.id = m.folderID
        WHERE h.header IN ('to', 'cc', 'bcc') AND h.identityID IN (SELECT value FROM json_each(?)) AND m.deleted = 0
        GROUP BY m.id, h.identityID HAVING NOT max(h.header = 'to')
        ORDER BY row_number() OVER (PARTITION BY h.identityID ORDER BY m.date DESC) > 1,
          h.identityID IN (SELECT value FROM json_each(?)) DESC, m.date DESC LIMIT ?
      SQL
      rows.to_h do |id, priority, mail|
        address, name = known[id]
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
         .sort_by { |c| [c.sent.positive? ? 0 : 1, -c.score, -c.count, c.address] }
    end

    # The people of a header who match *all* query terms, by their {#entries entry} in it, or
    # their address, and the name on their card.
    # FTS matched the *message*; going by the person keeps out a
    # co-recipient, the user's own address on a Sent message, and a mailbox that merely
    # shares a domain token with a full-address query. Tolerates the real-data noise:
    # missing brackets, quoted nicknames.
    #
    # @param header [Gloda::People::Header]
    # @param people [Array<Gloda::People::Person>] who is in it; any other address there is
    #   a part of a name.
    # @param needles [Array<Regexp>]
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
    # @param needles [Array<Regexp>]
    # @return [Boolean] whether it has, case and accents aside, a word for each of them.
    def match?(text, needles)
      folded = fold(text.to_s)
      needles.all? { |start| folded.match?(start) }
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
