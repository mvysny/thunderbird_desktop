# frozen_string_literal: true

require 'sqlite3'

module ThunderbirdDesktop
  # The cards in Thunderbird's address books, for {Contacts}: the Personal Address Book, Collected
  # Addresses, the user's other local books and the synced CardDAV ones. LDAP directories are left
  # out, as those are asked over the network.
  #
  #   books = AddressBooks.new(profile:, cache_dir: dir)
  #   cards, unsearched = books.read
  #   cards.first       # => #<data … name="Mira Koskinen", addresses=["mira@lumo.example", "mk@home.example"], …>
  #   unsearched        # => [#<data … name="Work", reason=:unreadable>]
  #   books.delete_snapshot
  #
  # Safe to share between threads.
  #
  # == Implementation details
  #
  # Which books there are is up to +prefs.js+, never to the files: a removed book's backup may stay.
  # The cards are kept until Thunderbird writes to their book, as photos make one of a gigabyte.
  #
  # @api private
  class AddressBooks
    # Somebody in a book.
    #
    # @!attribute [r] name
    #   @return [String] the display name, or else the first and last one, on one line; +""+ without any
    # @!attribute [r] addresses
    #   @return [Array<String>] lowercased; only those that a mail can be sent to
    # @!attribute [r] text
    #   @return [String] what a search looks in: every name, the nickname and the addresses
    class Card < Data.define(:name, :addresses, :text); end

    # @return [Hash{String => Hash{String => Object}}] the books of every profile, by their id in
    #   +prefs.js+, which has only what the user changed about them.
    BUILT_IN = {
      'pab' => { 'dirType' => 101, 'filename' => 'abook.sqlite', 'description' => 'Personal Address Book' },
      'history' => { 'dirType' => 101, 'filename' => 'history.sqlite', 'description' => 'Collected Addresses' }
    }.freeze

    # @return [Regexp] one +ldap_2.servers.<id>.<name>+ pref line, which any book has.
    PREF = /\Auser_pref\("ldap_2\.servers\.([^."]+)\.(dirType|filename|description)",\s*(.*)\);\s*\z/

    # @return [Regexp] a book's file: no path, or it could be any on the disk.
    FILE = /\A\w[\w.-]*\.sqlite\z/

    # @return [Integer] how much of a name is read, in characters; an address is shorter, or none.
    CAP = 1000

    # How often, and seconds apart, to try for a copy of a book that Thunderbird is writing to. Shorter than for the
    # mail index: a card is written in no time, and each of several books is waited for.
    #
    # @return [Hash{Symbol => Numeric}] {DatabaseSnapshot#refresh}'s.
    TRIES = { attempts: 3, backoff: 0.02 }.freeze

    # @return [String] what every SQLite file starts with.
    MAGIC = "SQLite format 3\0"

    # @return [Regexp] a vCard's +EMAIL+ line, unfolded, perhaps in a group: +ITEM1.EMAIL;TYPE="a:b":mk@x.example+.
    EMAIL = /\A(?:[\w-]+\.)?EMAIL(?:;(?>(?:[^":]|"[^"]*")*))?:(.*)\z/mn

    # @param profile [Profile]
    # @param cache_dir [String] a private folder for the copies, this instance's alone.
    # @return [AddressBooks]
    def initialize(profile:, cache_dir:)
      @profile = profile
      @cache_dir = cache_dir
      @snapshots = {}
      @cards = {}
      @lock = Mutex.new
    end

    # @return [Array(Array<Card>, Array<Contacts::Unsearched>)] the cards, those in Collected Addresses
    #   last, and the books that couldn't be read.
    def read
      @lock.synchronize do
        books = registry
        forget(@snapshots.keys - books.map { _1['filename'] })
        unsearched = []
        cards = books.flat_map do |book|
          cards_in(book['filename'])
        rescue Busy, SQLite3::Exception, SystemCallError, DatabaseSnapshot::CopyFailed => e
          reason = e.is_a?(Busy) ? :busy : :unreadable
          unsearched << Contacts::Unsearched.new(name: book['description'].to_s, reason:)
          []
        end
        [cards, unsearched]
      end
    end

    # Deletes the copies on disk; a later {#read} takes new ones.
    #
    # @return [void]
    def delete_snapshot
      @lock.synchronize { forget(@snapshots.keys) }
    end

    private

    # @return [Array<Hash{String => Object}>] each book's prefs, Collected Addresses last.
    def registry
      books = BUILT_IN.transform_values(&:dup)
      if File.file?(@profile.prefs_path)
        File.foreach(@profile.prefs_path, encoding: 'UTF-8') do |line|
          id, name, value = line.scrub.match(PREF)&.captures
          (books[id] ||= {})[name] = Accounts.pref_value(value) if id
        end
      end
      collected = books.delete('history')
      # A local one and a CardDAV one; an LDAP directory has no type.
      [*books.values, collected].select { |book| [101, 102].include?(book['dirType']) && book['filename'] }
                                .uniq { |book| book['filename'] }
    end

    # @param files [Array<String>] books'.
    # @return [void]
    def forget(files)
      files.each do |file|
        @snapshots.delete(file).delete
        @cards.delete(file)
      end
    end

    # @param file [String] a book's.
    # @return [Array<Card>] none if Thunderbird is still to create the file.
    # @raise [Busy]
    # @raise [SQLite3::Exception]
    # @raise [SystemCallError] also for a file that isn't in the profile folder.
    # @raise [DatabaseSnapshot::CopyFailed]
    def cards_in(file)
      raise Errno::EINVAL unless file.to_s.match?(FILE)

      source = File.join(@profile.dir, file)
      return [] unless File.size?(source)
      raise SQLite3::NotADatabaseException unless File.binread(source, MAGIC.size) == MAGIC

      snapshot = @snapshots[file] ||= DatabaseSnapshot.new(source:, dir: @cache_dir)
      @cards.delete(file) if snapshot.refresh(**TRIES)
      @cards[file] ||= SQLite3::Database.new(snapshot.path) { |db| break load(db) }
    end

    # @param db [SQLite3::Database]
    # @return [Array<Card>]
    def load(db)
      cards = Hash.new { |hash, id| hash[id] = {} }
      db.execute(<<~SQL, [CAP]) do |id, name, value|
        SELECT card, name, CASE name WHEN '_vCard' THEN value ELSE substr(value, 1, ?) END FROM properties
        WHERE name IN ('DisplayName', 'FirstName', 'LastName', 'NickName', 'PrimaryEmail', 'SecondEmail', '_vCard')
      SQL
        cards[id][name] = name == '_vCard' ? emails(value.to_s) : Utf8.of(value)
      end
      cards.values.map { |card| card_of(card) }
    end

    # @param properties [Hash{String => String, Array<String>}] by Thunderbird's names; +_vCard+'s are its addresses.
    # @return [Card]
    def card_of(properties)
      display, first, last, nickname = properties.values_at('DisplayName', 'FirstName', 'LastName', 'NickName')
      addresses = properties.values_at('PrimaryEmail', 'SecondEmail', '_vCard').flatten.compact
      addresses = addresses.map { |address| address.strip.downcase }.uniq
      addresses.select! { |address| address.length < CAP && InvalidAddress.bare?(address) }
      name = display.to_s.strip.empty? ? "#{first} #{last}" : display
      text = [display, first, last, nickname, *addresses].join(' ')
      Card.new(name: name.gsub(/[\s<>"]+/, ' ').strip, addresses:, text:)
    end

    # The addresses in a vCard, which alone has the third and later ones. Only their lines are
    # looked at, as a photo has thousands.
    #
    #   emails("BEGIN:VCARD\r\nFN:Mira\r\nEMAIL;PREF=1:mira@lumo.example\r\nITEM1.EMAIL:mk@home.exa\r\n mple\r\n…")
    #   # => ["mira@lumo.example", "mk@home.example"]
    #
    # @param vcard [String]
    # @return [Array<String>]
    def emails(vcard)
      vcard = vcard.dup.force_encoding(Encoding::BINARY) # String#b would copy the photo
      found = []
      finish = 0
      while (at = vcard.byteindex('EMAIL', finish))
        start = (vcard.byterindex("\n", at) || -1) + 1
        # A line goes on after a line break and a space.
        finish = vcard.byteindex(/\r?\n(?![ \t])/n, at) || vcard.bytesize
        found << vcard.byteslice(start...finish).gsub(/\r?\n[ \t]/n, '')[EMAIL, 1]
      end
      found.compact.map { |address| Utf8.of(address) }
    end
  end
end
