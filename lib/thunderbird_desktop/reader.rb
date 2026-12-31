# frozen_string_literal: true

module ThunderbirdDesktop
  # Reads one profile's mail, contacts and calendars, from {ThunderbirdDesktop.open}:
  #
  #   reader = ThunderbirdDesktop.open(profile: Profile.discover, cache_dir: '~/.cache/my-app')
  #   reader.health.index                                  # => :present
  #   reader.mail.search(query: 'invoice', limit: 10).hits
  #   reader.contacts.search(query: 'jon', limit: 5).hits
  #   reader.calendar.search(query: 'standup', limit: 10).hits
  #   reader.close
  #
  # It only reads, and writes to nothing but the cache folder; {Drafts} is what
  # opens something in Thunderbird.
  #
  # Every query works on a copy of Thunderbird's databases, taken by the first one
  # and renewed when Thunderbird has written since. The copies hold the user's
  # mail, so {#close} deletes them.
  #
  # Safe to share between threads.
  class Reader
    # What there is to read, to tell the user what is missing.
    #
    # @!attribute [r] profile
    #   @return [Profile]
    # @!attribute [r] thunderbird_version
    #   @return [String, nil] {Profile#thunderbird_version}
    # @!attribute [r] search_setting
    #   @return [Symbol] {Profile#gloda_setting}. An index can be +:present+ and
    #     this +:off+: then it is frozen, and misses the mail since
    # @!attribute [r] index
    #   @return [Symbol] the mail index: +:absent+, +:empty+ or +:present+
    # @!attribute [r] messages
    #   @return [Integer] those a mail search can return, copies counted one by one
    # @!attribute [r] newest
    #   @return [Time, nil] the latest message's date
    # @!attribute [r] events
    #   @return [Integer] {Calendar#event_count}
    # @!attribute [r] schemas
    #   @return [Hash{Symbol => Integer, nil}] the versions of the +:mail+ and
    #     +:calendar+ stores, 30 and 23 in Thunderbird 162; +nil+ without a store
    class Health < Data.define(:profile, :thunderbird_version, :search_setting, :index, :messages, :newest, :events,
                               :schemas)
    end

    # @return [Mailbox]
    attr_reader :mail

    # @return [Contacts]
    attr_reader :contacts

    # @return [Calendar]
    attr_reader :calendar

    # @param profile [Profile]
    # @param cache_dir [String] see {ThunderbirdDesktop.open}.
    def initialize(profile:, cache_dir:)
      cache_dir = File.expand_path(cache_dir)
      @profile = profile
      @gloda = Gloda.new(gloda_path: profile.gloda_path, cache_dir: File.join(cache_dir, 'mail'))
      @backend = Gloda::Mail.new(gloda: @gloda)
      @mail = Mailbox.new(backend: @backend, profile:)
      @books = AddressBooks.new(profile:, cache_dir: File.join(cache_dir, 'contacts'))
      @contacts = Contacts.new(gloda: @gloda, books: @books)
      @calendar = Calendar.new(profile:, cache_dir: File.join(cache_dir, 'calendar'))
    end

    # Takes the copies of the databases if there are none yet, but doesn't index
    # them, which is what a first search waits for.
    #
    # @return [Health]
    # @raise [Busy] when Thunderbird is busy and no copy exists yet.
    # @raise [ProfileError] as {Calendar#event_count}.
    # @raise [UnsupportedSchema]
    # @raise [UnreadableDatabase]
    def health
      stats = @backend.stats if @gloda.available?
      index = if stats.nil? then :absent
              else stats.messages.zero? ? :empty : :present
              end
      Health.new(profile: @profile, thunderbird_version: @profile.thunderbird_version,
                 search_setting: @profile.gloda_setting, index:, messages: stats&.messages || 0, newest: stats&.newest,
                 events: @calendar.event_count,
                 schemas: { mail: stats && @gloda.schema_version, calendar: @calendar.schema_version })
    end

    # Which of the user's addresses mail in these folders is answered from. For
    # one message, {Mailbox#reply_to} knows better: it sees whom it was sent to.
    #
    # @param folder_uris [Array<String>] {Mailbox::Message}'s.
    # @return [Array<Accounts::Identity>] each account's default one first.
    def identities_for(folder_uris)
      accounts = Accounts.read(@profile)
      folder_uris.flat_map { accounts.identities_for(_1) }.uniq
    end

    # Deletes the copies, and nothing else in the cache folder. A later query
    # takes new ones, so close again after it.
    #
    # @return [void]
    def close
      @gloda.delete_snapshot
      @books.delete_snapshot
      @calendar.delete_snapshot
    end
  end
end
