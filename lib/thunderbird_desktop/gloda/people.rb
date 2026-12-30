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
    # is that name too, unless the card came or changed later. Then nothing tells whose name is
    # where, and nobody of {#to} gets one, unless the mail has only one recipient.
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
      #   @return [String, nil] the header; +nil+ if nothing tells where it ends
      # @!attribute [r] cards
      #   @return [Hash{String => String}] the names in the address book by {Person#address}
      class Header < Data.define(:text, :cards); end

      # @return [Array<String>] the attributes that hold them, in +messages.jsonAttributes+.
      ATTRIBUTES = %w[from to recipients].freeze
      private_constant :ATTRIBUTES

      # An address in a {.plain} header, and what closes it.
      #
      # @return [Regexp]
      ADDRESS = /(?<![^\s<>,;:()"'])([^\s<>,;:()"'][^\s<>,;:()"]*@[^\s<>,;:()"']+)[>"',;)]*/
      private_constant :ADDRESS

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
      # @return [Header] of +To+; its text is +""+ if the mail has none.
      def to_header(cell)
        header = known(cell, to, added)
        return header if header

        text = up_to_last(cell)
        # What follows is the name of the only one, unless it looks like more of the header, or like the names
        # of more people, which are another mail's (design/thunderbird.md).
        if text && added.one? && !text.end_with?(',')
          name = cell.delete_prefix(text)[/\A (?!undefined\b)[[:alnum:]].*/m]
        end
        Header.new(text:, cards: name ? { added.first.address => name.strip } : {})
      end

      # @param cell [String] the mail's +c3author+.
      # @return [Header] of +From+; a card we don't know stays in the text, as it can only be the author's.
      def from_header(cell) = known(cell, [author].compact, [author].compact) || Header.new(text: cell, cards: {})

      private

      # @param cell [String]
      # @param people [Array<Person>] those in the header.
      # @param added [Array<Person>] those whose names follow it; nobody for a mail whose people the index lacks.
      # @return [Header, nil] +nil+ if one of the names isn't what we know.
      def known(cell, people, added)
        text = cell.dup
        names = added.reverse.map do |person|
          ['undefined', person.name, ''].find { |name| text.delete_suffix!(" #{name}") }
        end
        return unless names.all?

        nil while added.empty? && text.delete_suffix!(' undefined')
        cards = added.map(&:address).zip(names.reverse).to_h.reject { |_, name| name == 'undefined' }
        # A part of a name is left if we know only another part of it.
        Header.new(text:, cards:) if cards.empty? || header?(text, people)
      end

      # @param text [String]
      # @param people [Array<Person>]
      # @return [Boolean] whether it ends as a header of theirs does, and a part of a name hardly ever.
      def header?(text, people)
        text = text.rstrip
        return true if text.empty? || text.end_with?('>', ')', ';', ',', '"', "'")

        # Gloda quotes the bob lee of a bob lee@x.example that isn't quoted.
        plain = ->(address) { self.class.plain(address).delete('"\\') }
        text = plain[text]
        people.any? { |person| text.end_with?(plain[person.address]) }
      end

      # @param cell [String]
      # @return [String, nil] up to where each of {#to} has had their address; +nil+ if somebody's isn't found.
      def up_to_last(cell)
        text = self.class.plain(cell)
        missing = to.to_set { |person| self.class.plain(person.address) }
        return cell[/\A.*?:\s*;/m].to_s if missing.empty? # undisclosed-recipients: ;

        text.scan(ADDRESS) do |(address)|
          missing.delete(address)
          next unless missing.empty?

          # Not in ADDRESS, where a \1 for the 'bob@x.example' <bob@x.example> would make the scan quadratic.
          last = Regexp.last_match
          again = text.match(/\G["']+\s+<#{Regexp.escape(address)}>[>"',;)]*/, last.end(1))
          return cell[0, (again || last).end(0)]
        end
        nil
      end
    end
  end
end
