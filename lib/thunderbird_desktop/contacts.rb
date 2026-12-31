# frozen_string_literal: true

require 'json'
require 'sqlite3'

module ThunderbirdDesktop
  # The people in the user's address books, and those they have mail from or to: find
  # somebody's address by name, and tell whom the user has written to before.
  #
  #   reader.contacts.search(query: 'jon', limit: 5).hits.map(&:address)  # => ["jon@acme.com", …], best first
  #   reader.contacts.domains_sent_to(['acme.com', 'lumo.example'])       # => ["acme.com"]
  #
  # Safe to share between threads: no state of its own, and {Gloda} locks.
  #
  # == Implementation details
  #
  # A mail counts for the people that Gloda's own rows have for it. Somebody is found by their card, by
  # the one name Gloda has for all their mails, or by another in a decoded +c3author+ / +c4recipients+,
  # which lack the +Cc+ and +Bcc+ people. A poster's in a mailing list's +From+, +Jon Snow via Dev+, isn't the
  # list's. Never go by +identities+ alone: it has every author, so a domain
  # that only ever wrote to the user would count as known.
  class Contacts
    # @return [Integer] max messages whose text {#search} reads for names — bounds work on a very
    #   common name or a short start of one ({#candidates}). When more match, somebody can be missing,
    #   for a whole word too, if only the text of their mails has the name: not their card, nor Gloda.
    SCAN = 2000

    # @return [Integer] what a mail that the user sent adds to {Contact#score}, beyond the 1 of any mail.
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
    #   @return [String, nil] the one on their card, or else the matching one seen most, or the one Gloda has if
    #     their address isn't garbled there
    # @!attribute [r] count
    #   @return [Integer] in how many mails it appears, under any name; two people share the numbers if Gloda has
    #     one garbled address for both, as it can for +jörg@x.example+ and +jürg@x.example+
    # @!attribute [r] sent
    #   @return [Integer] how many of those the user sent
    # @!attribute [r] score
    #   @return [Integer] +count+ plus {SENT_WEIGHT} times +sent+, for the order of {Contacts#search}
    # @!attribute [r] sources
    #   @return [Array<Symbol>] where the address is: +:address_book+, +:mail+ or both
    class Contact < Data.define(:address, :name, :count, :sent, :score, :sources)
      # @param address [String]
      # @param name [String, nil]
      # @param count [Integer]
      # @param sent [Integer]
      # @param score [Integer]
      # @param sources [Array<Symbol>]
      def initialize(address:, name:, count:, sent:, score:, sources: [:mail]) = super
    end

    # What a search couldn't look in.
    #
    # @!attribute [r] name
    #   @return [String] an address book's name in Thunderbird, or +"mail index"+
    # @!attribute [r] reason
    #   @return [Symbol] +:empty+ for a mail index that is missing or holds no mail, as in {EmptyIndex};
    #     +:busy+ for a book that Thunderbird keeps writing to; +:unreadable+ for a damaged one
    class Unsearched < Data.define(:name, :reason); end

    # What a search found.
    #
    # @!attribute [r] hits
    #   @return [Array<Contact>] best first, one per address
    # @!attribute [r] more
    #   @return [Boolean] see {#more?}
    # @!attribute [r] unsearched
    #   @return [Array<Unsearched>] where somebody could be who wasn't found
    class Page < Data.define(:hits, :more, :unsearched)
      # @param hits [Array<Contact>]
      # @param more [Boolean]
      # @param unsearched [Array<Unsearched>]
      def initialize(hits:, more:, unsearched: []) = super

      # @return [Boolean] whether more matched than +limit+.
      def more? = more
    end

    # @param gloda [Gloda] the mail store whose snapshot this queries.
    # @param books [AddressBooks]
    # @return [Contacts]
    def initialize(gloda:, books:)
      @gloda = gloda
      @books = books
    end

    # Finds the email addresses of a name (or partial address), in the address books and in the
    # user's *own correspondence graph*: from the name a user gives to the address a mail
    # needs.
    #
    #   contacts.search(query: 'martin', limit: 5).hits
    #   # => [#<data Contact address="martin@vysny.me", name="Martin Vysny",
    #   #      count=42, sent=12, score=78, sources=[:address_book, :mail]>, …]
    #
    # Each word of the +query+ must be the start of one in the person's name or address, case and
    # accents aside (but +strauss+ may miss a +Strauß+): +mar vys+ and +martin@vys+ find him too, +artin+
    # doesn't. A card's names, nickname and addresses count together, and it gives a hit per address.
    #
    # A mailing list isn't found by the poster's name in +From: Jon Snow via Dev <dev@lists.example>+, nor by that in
    # the +To+ of a reply, nor by an address in such a name. It is if no such mail has a usable +List-Post+ and is
    # downloaded whole, or if a card has the name. A name without the word +via+ finds it too, in a +To+, or in the
    # +From+ of a mail whose +List-Post+ is missing, unusable or not downloaded.
    # Somebody known from +Cc+ alone isn't found by name once a mail from their address has it as its +List-Post+ too:
    # a list, or a person in whose name a stranger sent such a mail.
    #
    # First comes an address that is the whole +query+, then whoever is in a book or was mailed by the user
    # (+D_contacts_order+), then the rest; among equals by {Contact#score}, +count+ and address. Never
    # auto-picks — several people/addresses come back and disambiguation is
    # the caller's job (silently choosing one sends mail to
    # the wrong person). Reverse lookup (address → who?) is
    # the same call with the address as +query+.
    #
    # @param query [String] a name or address, or the start of one, e.g. "Jon Snow" or "jon@ac".
    # @param limit [Integer] max candidates returned.
    # @return [Page] without hits when the query has no alphanumeric terms or
    #   nothing matches.
    # @raise [EmptyIndex] when nobody is found and there is no mail to search.
    # @raise [Busy] as {Gloda#with_fresh_db}, for the mail index; a book is in {Page#unsearched} instead.
    # @raise [UnsupportedSchema]
    # @raise [UnreadableDatabase]
    def search(query:, limit:)
      # Composed, as an accent of its own would split the word.
      query = Utf8.of(query).unicode_normalize(:nfc)
      # Folded before it is split, as the names are: हिन्दी is two words with its marks and one without.
      terms, words = [query, fold(query)].map { |text| text.scan(/[[:alnum:]]+/).uniq }
      return Page.new(hits: [], more: false) if terms.empty? || words.empty?

      needles = words.map { |word| /(?<![[:alnum:]])#{word}/ }
      cards, unsearched = @books.read
      carded = cards.select { |card| match?(card.text, needles) }.flat_map(&:addresses).to_set
      mailed = @gloda.available? ? @gloda.with_fresh_db(fts: true) { |db| mailed(db, terms, needles, carded) } : {}
      if mailed.empty? && @gloda.empty?
        raise EmptyIndex if carded.empty?

        unsearched << Unsearched.new(name: 'mail index', reason: :empty)
      end
      found = rank(query.strip.downcase, carded, mailed, cards)
      Page.new(hits: found.first(limit), more: found.size > limit, unsearched:)
    end

    # Which of +domains+ the user has *sent* mail to: a recipient of a
    # message in a Sent folder, be it in +To+, +Cc+ or +Bcc+.
    #
    #   contacts.domains_sent_to(['acme.com', 'lumo.example'])  # => ['acme.com']
    #
    # Received mail doesn't count, as anybody can write to the user, nor sent mail archived out of the Sent folder.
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

    # Everybody found, best first: {#search} tells the order.
    #
    # @param query [String] lowercased.
    # @param carded [Set<String>] the addresses of the cards that match.
    # @param mailed [Hash{String => Hash{Symbol => Object}}] {#mailed}.
    # @param cards [Array<AddressBooks::Card>] all of them, those whose name is to be shown first.
    # @return [Array<Contact>]
    def rank(query, carded, mailed, cards)
      books = {}
      cards.each { |card| card.addresses.each { |address| books[address] = card.name if books[address].to_s.empty? } }
      ranked = (carded | mailed.keys).map do |address|
        mail = mailed[address]
        count, sent = mail ? mail.values_at(:count, :sent) : [0, 0]
        name = [books[address], mail && mail[:name]].find { |text| !text.to_s.empty? }
        sources = [(:address_book if books.key?(address)), (:mail if mail)].compact
        contact = Contact.new(address:, name:, count:, sent:, score: count + (SENT_WEIGHT * sent), sources:)
        known = books.key?(address) || sent.positive?
        [[address == query ? 0 : 1, known ? 0 : 1, -contact.score, -count, address], contact]
      end
      ranked.sort_by(&:first).map(&:last)
    end

    # Whoever matches in the mails, and those of +carded+ who are in one:
    #
    #   mailed(db, %w[mira], needles, Set[])
    #   # => { "mira@lumo.example" => { count: 42, sent: 12, name: "Mira Koskinen" }, … }
    #
    # @param db [SQLite3::Database]
    # @param terms [Array<String>]
    # @param needles [Array<Regexp>] each finds the start of a {#fold}ed word.
    # @param carded [Set<String>] addresses.
    # @return [Hash{String => Hash{Symbol => Object}}] by address.
    def mailed(db, terms, needles, carded)
      written = names(db, candidates(db, terms), needles)
      people = db.execute(<<~SQL).select do |_, address, name|
        SELECT i.id, i.value, p.name FROM identities i
        LEFT JOIN contacts p ON p.id = i.contactID AND i.id NOT IN (SELECT identityID FROM list_posts)
        WHERE i.kind = 'email'
      SQL
        carded.include?(address) || written.key?(address) ||
          (match?("#{name} #{address}", needles) && address?(address, name))
      end
      # Gloda can have an address twice, whole and garbled, and one garbled address for two people.
      people = people.flat_map { |row| (written[row[1]]&.keys || [row[1]]).map { |address| [address, row] } }
                     .group_by(&:first).transform_values { |pairs| pairs.map(&:last) }
      counts = counts(db, people.values.map { |rows| rows.map(&:first) })
      people.each_with_index.filter_map do |(address, rows), i|
        count, sent = counts[i]
        next unless count # only in deleted mails

        names = rows.flat_map { |_, gloda_address, _| written.dig(gloda_address, address).to_a }
        name = names.max_by { |text, times| [times, text.length, text] }&.first
        # A garbled address can be another's too, and the name theirs.
        name ||= rows.reject { |_, gloda_address, _| gloda_address.include?("\uFFFD") }
                     .map { |_, gloda_address, gloda_name| own_name(gloda_name, gloda_address) }.max
        [address, { count:, sent:, name: }]
      end.to_h
    end

    # The authors and +To+ recipients of these mails who match, under the names that the mails wrote:
    #
    #   names(db, [7, 8], needles)  # => { "mira@lumo.example" => { "mira@lumo.example" => { "Mira" => 2 } } }
    #
    # @param db [SQLite3::Database]
    # @param ids [Array<Integer>] of +messages+; the first {SCAN} that match are read.
    # @param needles [Array<Regexp>]
    # @return [Hash{String => Hash{String => Hash{String => Integer}}}] by the address that Gloda has, which
    #   can be garbled, and the one in the mail: in how many mails each name is.
    def names(db, ids, needles)
      rows = db.execute(<<~SQL, [JSON.generate(ids)])
        SELECT c.docid, c.docid IN (SELECT messageID FROM list_posts), c.c3author, c.c4recipients
        FROM json_each(?) j CROSS JOIN messagesText_content c ON c.docid = j.value
      SQL
      rows = rows.filter_map do |id, list_post, author, recipients|
        author = author.to_s.scan(EMAIL_RE).join(', ') if list_post == 1
        texts = [author, recipients].map { |text| text if match?(text, needles) }
        [id, *texts] if texts.any?
      end.first(SCAN)
      mails = Gloda::People.of(db, rows.map(&:first))
      lists = db.execute('SELECT value FROM identities WHERE id IN (SELECT identityID FROM list_posts)').flatten.to_set
      rows.each_with_object({}) do |(id, author, recipients), all|
        people = mails[id]
        found = author ? extract(people.from_header(author), [people.author].compact, needles, lists) : {}
        # Of a mailing list without a List-Post, To has the name, and From may have the poster's.
        named = recipients ? extract(people.to_header(recipients), people.to, needles, lists) : {}
        found.update(named) { |_, poster, list| list.empty? ? poster : list }
        found.each do |(gloda_address, address), name|
          names = (all[gloda_address] ||= {})[address] ||= Hash.new(0)
          names[name] += 1 unless name.empty?
        end
      end
    end

    # The mails to look for names in: the {SCAN} best that have any of the terms as a whole word,
    # and the {SCAN} best that have words starting with each of them. The first are
    # for the +Jon+ that more mails to a +Jonathan+ would push out, and for a word that FTS5 has otherwise
    # than {#fold}: of +Nguyễn Văn+ it finds only the +van+.
    #
    # @param db [SQLite3::Database]
    # @param terms [Array<String>]
    # @return [Array<Integer>] ids of +messages+.
    def candidates(db, terms)
      words = terms.map { |term| %("#{term}") }
      starts = words.map { |word| "#{word}*" }.join(' AND ')
      ids = ["{c3author c4recipients} : (#{words.join(' OR ')})",
             "{c3author} : (#{starts}) OR {c4recipients} : (#{starts})"].flat_map do |match|
        db.execute(<<~SQL, [match, SCAN])
          SELECT m.id FROM fts JOIN messages m ON m.id = fts.rowid
          WHERE fts MATCH ? AND m.deleted = 0 ORDER BY bm25(fts), m.date DESC LIMIT ?
        SQL
      end
      ids.flatten.uniq
    end

    # @param db [SQLite3::Database]
    # @param people [Array<Array<Integer>>] the ids of each one's +identities+.
    # @return [Hash{Integer => Array(Integer, Integer)}] by index, in how many mails each of them is, and how
    #   many of those the user sent; without those who are in none.
    def counts(db, people)
      rows = db.execute(<<~SQL, [SENT_PRIORITY, JSON.generate(people)])
        SELECT j.key, count(DISTINCT m.id), count(DISTINCT CASE fl.indexingPriority WHEN ? THEN m.id END)
        FROM json_each(?) j CROSS JOIN json_each(j.value) i
        CROSS JOIN messageAttributes a ON a.value = i.value AND a.attributeID =
          (SELECT id FROM attributeDefinitions WHERE extensionName = 'built-in' AND name = 'involves')
        CROSS JOIN messages m ON m.id = a.messageID
        LEFT JOIN folderLocations fl ON fl.id = m.folderID WHERE m.deleted = 0 GROUP BY j.key
      SQL
      rows.to_h { |i, *numbers| [i, numbers] }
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

    # The people of a header who match *all* query terms, by their {#entries entry} in it.
    # FTS matched the *message*; going by the person keeps out a
    # co-recipient, the user's own address on a Sent message, and a mailbox that merely
    # shares a domain token with a full-address query. Tolerates the real-data noise:
    # missing brackets, quoted nicknames.
    #
    # @param text [String, nil] the header's.
    # @param people [Array<Gloda::People::Person>] who is in it; any other address there is
    #   a part of a name.
    # @param needles [Array<Regexp>]
    # @param lists [Set<String>] the known mailing lists, by Gloda's address. +Jon Snow via Dev
    #   <dev@lists.example>+ matches by the address alone if it is one.
    # @return [Hash{Array(String, String) => String}] the name (+""+ if none), by Gloda's address and the one there.
    def extract(text, people, needles, lists)
      by_address = nil
      entries(text.to_s).each_with_object({}) do |entry, found|
        next unless match?(entry, needles)

        by_address ||= people.to_h { |person| [Gloda::People.plain(person.address), person] }
                             .merge(people.to_h { |person| [person.address, person] })
        emails = entry.scan(EMAIL_RE)
        emails.each do |email|
          person = by_address[email.downcase] || by_address[Gloda::People.plain(email)] or next
          # A reply to a list's post has the poster's name in To, and a post whose List-Post Gloda lacks in From.
          # Thunderbird takes no such name for the list's either, when it collects addresses (design/thunderbird.md,
          # "Address books"). In the whole entry, as the name can have an address: 'jon@snow.example' via Dev.
          posted = lists.include?(person.address) && entry.match?(/\svia\s/)
          next if posted && !match?(email, needles)

          found[[person.address, email.downcase]] = posted ? '' : entry_name(entry, emails.first)
        end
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
  end
end
