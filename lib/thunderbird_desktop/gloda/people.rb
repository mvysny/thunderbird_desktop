# frozen_string_literal: true

require 'json'

module ThunderbirdDesktop
  class Gloda
    # The people of one mail, as Gloda parsed them from its headers. They tell
    # where a header ends in Gloda's text of it, as Gloda adds names there:
    #
    #   gloda.with_fresh_db do |db|
    #     people = Gloda::People.of(db, [7])[7]
    #     people.to.map(&:address)    # => ["tomas@garden.example"]
    #     people.to_header('tomas@garden.example Tomas Berg undefined')  # => "tomas@garden.example"
    #     people.author_texts('juha@inbox.example Salo, Juha')  # => ["juha@inbox.example", "Salo, Juha"]
    #   end
    #
    # == Implementation details
    #
    # Gloda appends a space and a name for each person of {#added}, in that order: the
    # one on their card in the address book, or +undefined+ without a card. {Person#name} is
    # the card's too, unless the card came after the person's first mail. Then
    # the header is taken to end at its last address.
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
      #     or else the address
      class Person < Data.define(:address, :name); end

      # @return [Array<String>] the attributes that hold them, in +messages.jsonAttributes+.
      ATTRIBUTES = %w[from to recipients].freeze
      private_constant :ATTRIBUTES

      # What may follow the address that a header ends with: +>+, a quote, a group's +;+, +(Bob Lee)+.
      #
      # @return [Regexp]
      CLOSING = /[\s>"',;)\]]*(?:\([^<>@]*\)[\s;]*)?\z/
      private_constant :CLOSING

      # @return [Integer] how many characters {CLOSING} is looked for in, with the address before it.
      LAST = 400
      private_constant :LAST

      # @return [Integer] how many people a header's end is looked for by, each of them in the whole
      #   text. A mail to more, with a card that came later, may show fewer in {#to_header}.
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
          SELECT id, json_extract(jsonAttributes, ?, ?, ?) FROM messages WHERE id IN (SELECT value FROM json_each(?))
        SQL
        mails = rows.to_h { |id, json| [id, JSON.parse(json || '[]').map { Array(_1) }] }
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

      # @param cell [String, nil] the mail's +c4recipients+.
      # @return [String, nil] its +To+ header, +""+ if it has none; +nil+ stays +nil+.
      def to_header(cell) = cell && header(cell, to, added)

      # The +From+ header up to the author, and the author's name in the address book, also if
      # the card came later than {Person#name}.
      #
      # @param cell [String] the mail's +c3author+.
      # @return [Array(String, String)] both +""+ if Gloda has no author; the name if they have no card.
      def author_texts(cell)
        return ['', ''] unless author

        header = header(cell, [author], [author])
        name = cell.delete_prefix(header).strip
        # After a comma it is another author.
        nameless = name == 'undefined' || header.empty? || header.rstrip.end_with?(',')
        [header, nameless ? '' : name]
      end

      private

      # @param cell [String]
      # @param people [Array<Person>] those in the header.
      # @param added [Array<Person>] those whose names may follow it.
      # @return [String]
      def header(cell, people, added)
        return cell if added.empty?

        rest = cell.dup
        known = added.reverse_each.all? do |person|
          [person.name, 'undefined', ''].any? { |name| rest.delete_suffix!(" #{name}") }
        end
        # A part of a card's name is left if we know only another part of it.
        return rest if known && ends_with_one_of?(rest, people)
        return cell[/\A.*?:\s*;/m].to_s if people.empty? # undisclosed-recipients: ;

        text = self.class.plain(cell)
        cell[0, people.last(MANY).filter_map { |person| end_of(text, person) }.max || 0]
      end

      # @param text [String]
      # @param people [Array<Person>] none for an empty group, or no header at all.
      # @return [Boolean]
      def ends_with_one_of?(text, people)
        last = text[-LAST..] || text
        return last.match?(/(?:\A|:\s*;)\s*\z/) if people.empty?

        last = self.class.plain(last).sub(CLOSING, '')
        people.any? { |person| spellings(person).any? { last.end_with?(_1) } }
      end

      # @param text [String] {#plain}.
      # @param person [Person]
      # @return [Integer, nil] where their address first ends, with what closes it. After a
      #   name that is the address, +'eve@x.example' <eve@x.example>+, it is the second one.
      def end_of(text, person)
        spellings(person).filter_map do |address|
          address = Regexp.escape(address)
          text.match(/(?<![^\s<>,;:"'(])#{address}(?![\w-]|\.\w)
                      (?:[)\]"'\s]*<\s*(?:mailto:)?#{address})?[>"',;)\]]*(?:\s+[>,;])?/x)&.end(0)
        end.min
      end

      # Gloda quotes the +bob lee+ of a +bob lee@x.example+ that isn't quoted.
      #
      # @param person [Person]
      # @return [Array<String>] how a {#plain} header may have the address.
      def spellings(person)
        address = self.class.plain(person.address)
        address.include?('"') ? [address, address.delete('"\\')] : [address]
      end
    end
  end
end
