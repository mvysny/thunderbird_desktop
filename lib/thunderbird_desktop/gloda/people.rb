# frozen_string_literal: true

require 'json'

module ThunderbirdDesktop
  class Gloda
    # The people of one mail, as Gloda parsed them from its headers. With them its text of
    # a header can be told from the names on cards of the address book that Gloda adds to it:
    #
    #   gloda.with_fresh_db do |db|
    #     people = Gloda::People.of(db, [7])[7]
    #     people.to.map(&:address)    # => ["mira@lumo.example", "tomas@garden.example"]
    #     to = people.to_header('Mira <mira@lumo.example>, tomas@garden.example undefined Tomas Berg')
    #     to.text                     # => "Mira <mira@lumo.example>, tomas@garden.example"
    #     to.cards                    # => { "tomas@garden.example" => "Tomas Berg" }
    #   end
    #
    # == Implementation details
    #
    # Gloda appends a space and a name for each person of {#added}, in that order: the one on
    # the card they had when it indexed the mail, or +undefined+ without a card. {Person#name}
    # is that name too, unless the card came or changed later.
    #
    # @!attribute [r] author
    #   @return [Person, nil] one of them, if there are several
    # @!attribute [r] to
    #   @return [Array<Person>] those in +To+, in no order
    # @!attribute [r] added
    #   @return [Array<Person>] those in +To+, +Cc+ and +Bcc+ but the author, each once
    class People < Data.define(:author, :to, :added)
      # @!attribute [r] address
      #   @return [String] lowercased; what a header has instead, as in +To: Recipients+, is one too
      # @!attribute [r] name
      #   @return [String] the one on their card, or that of the first mail with the address,
      #     a stranger's maybe, or else the address
      class Person < Data.define(:address, :name); end

      # What Gloda's text of a header says.
      #
      # @!attribute [r] text
      #   @return [String] the header, for showing. Where its end can't be told, a part of a
      #     name from the address book may follow.
      # @!attribute [r] certain
      #   @return [String] as much of it as has no such name, for finding people
      # @!attribute [r] cards
      #   @return [Hash{String => String}] the names in the address book by {Person#address}
      class Header < Data.define(:text, :certain, :cards); end

      # @return [Array<String>] the attributes that hold them, in +messages.jsonAttributes+.
      ATTRIBUTES = %w[from to recipients].freeze
      private_constant :ATTRIBUTES

      # What may follow an address: +>+, a quote, a separator.
      #
      # @return [Regexp]
      CLOSING = /[>"',;)\]]*(?:\s+[>,;])?/
      private_constant :CLOSING

      # The +(Bob (work) Lee)+ after an address.
      #
      # @return [Regexp]
      COMMENT = /(?:\s*+\((?>[^()]|\([^()]*\))*+\);?)?/
      private_constant :COMMENT

      # @return [Integer] how many people a header's end is looked for by, each of them in the whole text.
      MANY = 1000
      private_constant :MANY

      # @param db [SQLite3::Database] {Gloda#with_fresh_db}'s.
      # @param ids [Array<Integer>] of +messages+.
      # @return [Hash{Integer => People}] by those ids; nobody for one that Gloda has no people of.
      def self.of(db, ids)
        attributes = db.execute(<<~SQL, [JSON.generate(ATTRIBUTES)]).to_h
          SELECT name, id FROM attributeDefinitions
          WHERE extensionName = 'built-in' AND name IN (SELECT value FROM json_each(?))
        SQL
        paths = ATTRIBUTES.map { %($."#{attributes[_1]}") }
        rows = db.execute(<<~SQL, [*paths, JSON.generate(ids)])
          SELECT id, json_extract(jsonAttributes, ?, ?, ?) FROM messages
          WHERE id IN (SELECT value FROM json_each(?)) AND json_valid(jsonAttributes)
        SQL
        mails = rows.to_h { |id, json| [id, JSON.parse(json).map { Array(_1) }] }
        persons = db.execute(<<~SQL, [JSON.generate(mails.values.flatten.uniq)])
          SELECT i.id, i.value, coalesce(p.name, i.value) FROM identities i LEFT JOIN contacts p ON p.id = i.contactID
          WHERE i.id IN (SELECT value FROM json_each(?))
        SQL
        persons = persons.to_h { |id, address, name| [id, Person.new(address:, name:)] }
        found = Hash.new(new(author: nil, to: [], added: []))
        mails.each do |id, (from, *others)|
          to, added = [0, 1].map { persons.values_at(*others[_1]).compact }
          found[id] = new(author: persons[from&.first], to:, added:)
        end
        found
      end

      # Makes addresses comparable: Gloda's rows have a garbled one, +j\uFFFDrg@x.example+, of a
      # header with +jörg@x.example+ unencoded.
      #
      #   Gloda::People.plain('Jörg@x.example')  # => "j?rg@x.example"
      #
      # @param text [String]
      # @return [String] of the same length.
      def self.plain(text) = text.downcase(:ascii).tr("^\0-\x7F", '?')

      # @param cell [String] the mail's +c4recipients+.
      # @return [Header] of +To+; all +""+ if the mail has none.
      def to_header(cell) = header(cell, to, added)

      # @param cell [String] the mail's +c3author+.
      # @return [Header] of +From+.
      def from_header(cell) = header(cell, [author].compact, [author].compact)

      private

      # @param cell [String]
      # @param people [Array<Person>] those in the header.
      # @param added [Array<Person>] those whose names may follow it.
      # @return [Header]
      def header(cell, people, added)
        rest, names = take_off(cell, added)
        # A part of a card's name is left if we know only another part of it.
        if names.size == added.size && (names.none? || header?(rest, people))
          return Header.new(text: rest, certain: rest, cards: added.map(&:address).zip(names).to_h.compact)
        end

        first, last = ends(cell, people)
        return Header.new(text: rest, certain: '', cards: {}) unless last

        certain = cell[0, first]
        # After a separator it is more of the header.
        cards = first == last && !certain.match?(/[,;]\z/) ? some_cards(cell[last..], added) : {}
        Header.new(text: cell[0, last], certain:, cards:)
      end

      # Takes the names off the end of a text, the last person's first, until one isn't what we know.
      #
      #   take_off('mira@x.example undefined Bob Lee', [mira, bob])  # => ["mira@x.example", [nil, "Bob Lee"]]
      #
      # @param text [String]
      # @param added [Array<Person>] nobody for a mail whose people the index lacks.
      # @return [Array(String, Array<String, nil>)] what is left, and the names of the last people, +nil+
      #   for each without a card.
      def take_off(text, added)
        rest = text.dup
        names = []
        added.reverse_each do |person|
          name = ['undefined', person.name, ''].find { rest.delete_suffix!(" #{_1}") } or break
          names << (name unless name == 'undefined')
        end
        nil while added.empty? && rest.delete_suffix!(' undefined')
        [rest, names.reverse]
      end

      # The names we know at the end, or that of the only one with a card. With two of them,
      # nothing tells where a name ends that we don't know, or know only a part of.
      #
      #   some_cards(' undefined Tomas Berg', [mira, tomas])  # => { "tomas@garden.example" => "Tomas Berg" }
      #
      # @param names [String] what follows the header.
      # @param added [Array<Person>]
      # @return [Hash{String => String}]
      def some_cards(names, added)
        name = names.dup
        after = 0
        after += 1 while name.delete_suffix!(' undefined')
        before = 0
        before += 1 while name.delete_prefix!(' undefined')
        return { added[before].address => name.strip } if before + after + 1 == added.size

        known = take_off(names, added).last
        added.last(known.size).map(&:address).zip(known).to_h.compact
      end

      # @param text [String]
      # @param people [Array<Person>] as in {#ends}.
      # @return [Boolean] whether it ends as a header does, and a part of a name hardly ever.
      def header?(text, people)
        text = self.class.plain(text.rstrip)
        text.empty? || text.end_with?('>', ')', ';', ',', '"', "'") ||
          people.any? { |person| text.end_with?(person.address) } ||
          people.any? { |person| text.end_with?(*spellings(person)) }
      end

      # @param text [String]
      # @param people [Array<Person>] those in the header; none for an empty group, or no header at all.
      # @return [Array(Integer, Integer), nil] where the header ends at the earliest and at the
      #   latest, as the last address may stand in a name too; +nil+ if somebody's isn't found.
      def ends(text, people)
        return [text[/\A.*?:\s*;/m].to_s.size] * 2 if people.empty? # undisclosed-recipients: ;
        return if people.size > MANY

        text = self.class.plain(text)
        found = people.map { |person| ends_of(text, person) }
        found.transpose.map(&:max) if found.all?
      end

      # @param text [String] {#plain}.
      # @param person [Person]
      # @return [Array(Integer, Integer), nil] where their first and their last address ends. After a
      #   name that is the address, +'eve@x.example' <eve@x.example>+, the first is the second one.
      def ends_of(text, person)
        address = Regexp.union(spellings(person))
        start = /(?<![^\s<>,;:"'(])#{address}(?![\w-]|\.\w)/
        first = text.match(/#{start}(?:[)\]"'\s]*<\s*(?:mailto:)?#{address})?#{CLOSING}/) or return
        text.rindex(/#{start}#{CLOSING}#{COMMENT}/)
        [first.end(0), Regexp.last_match.end(0)]
      end

      # Gloda quotes the +bob lee+ of a +bob lee@x.example+ that isn't quoted.
      #
      # @param person [Person]
      # @return [Array<String>] how a {#plain} header may have the address.
      def spellings(person)
        address = self.class.plain(person.address)
        [address, address.delete('"\\')].uniq
      end
    end
  end
end
