# frozen_string_literal: true

require 'mail'

module ThunderbirdDesktop
  # Whom a reply to a stored message goes to, from which of the user's
  # addresses, and in which thread; {ReplyDraft} makes the draft of it:
  #
  #   reply = Reply.for(message_id: 'plan-3@lumo.example', backend: gloda_mail, profile:, all: true)
  #   reply.from     # => #<data Identity email="me@example.com", name="Me Myself">, the address the mail reached
  #   reply.to       # => ["mira@lumo.example"], its Reply-To, else its From
  #   reply.cc       # => ["ilse@example.com"], everyone else it went to, but the user
  #   reply.subject  # => "Re: Plans"
  #   reply.thread   # => ["plan-1@lumo.example", "plan-2@example.com", "plan-3@lumo.example"]
  #   reply.author   # => "Mira Koskinen", for ReplyDraft.quote
  #   ReplyDraft.build(from: reply.from, to: reply.to, cc: reply.cc, subject: reply.subject,
  #                    thread: reply.thread, body: 'Thursday works.')
  #
  # **The addresses are unvetted.** Whoever sent the original chose them, a
  # +Reply-To+ that isn't its +From+ included, and wrote +subject+ and +author+:
  # check them, or show them to the user, before anything is sent. Only +thread+
  # is filtered, by {ReplyDraft.references}.
  #
  # * +from+ — +Accounts::Identity+, or +nil+ when no account sends from there.
  # * +to+ — +Array<String>+, bare addresses; empty when the original names no
  #   readable one.
  # * +cc+ — +Array<String>+, empty unless asked for +all+.
  # * +subject+ — +String+.
  # * +thread+ — +Array<String>+, Message-IDs without brackets, oldest first, the
  #   original's own last.
  # * +author+ — +String+, the original's display name, else its address.
  # * +own+ — +Boolean+, see {#own?}.
  Reply = Data.define(:from, :to, :cc, :subject, :thread, :author, :own) do
    # @param message_id [String] a {Gloda::Mail#search} handle.
    # @param backend [Gloda::Mail]
    # @param profile [Profile] whose +prefs.js+ names the user's addresses, and
    #   whose offline store has the headers that Gloda doesn't keep.
    # @param all [Boolean] also address the original's other recipients.
    # @return [Reply, nil] +nil+ when there is no such message.
    # @raise [NotDownloaded]
    # @raise [NoMessageId]
    # @raise [NotStored]
    # @raise [MessageStore::Error] when the store can't be read.
    # @raise [DatabaseSnapshot::TornError] as {Gloda#with_fresh_db}.
    def self.for(message_id:, backend:, profile:, all: false)
      record = backend.read(message_id:) or return
      raise NotDownloaded unless record[:downloaded]
      raise NoMessageId if record[:message_id].start_with?('gloda:')

      header = header_of(record, profile)
      accounts = Accounts.read(profile)
      mine = accounts.identities.map { _1.email.downcase }
      sender = addresses(header, 'From')
      to = addresses(header, 'Reply-To').then { _1.empty? ? sender : _1 }
      new(from: identity(header, record[:folder_uris].first, accounts), to:,
          cc: all ? others(header, to + mine) : [],
          subject: "Re: #{record[:subject]}".strip,
          thread: ReplyDraft.references([*chain(header), record[:message_id]]),
          author: author(header, sender), own: sender.any? { mine.include?(_1.downcase) })
    end

    # Whether the user wrote the original, going by its +From+, which anyone can
    # forge. A reply to it goes to the user, and quotes to anyone added what the
    # user may have told only its recipients.
    #
    # @return [Boolean]
    def own? = own

    # @param record [Hash] from {Gloda::Mail#read}.
    # @return [Mail::Message] the stored copy's headers, without its body.
    # @raise [NotStored]
    def self.header_of(record, profile)
      raw = MessageStore.new(profile:).raw_message(message_id: record[:message_id], folder_uris: record[:folder_uris]) or
        raise NotStored
      ::Mail.new(raw[/\A.*?\r?\n\r?\n/m] || raw)
    end
    private_class_method :header_of

    # @return [Array<String>] the header's addresses; none when it is absent or
    #   doesn't parse as addresses.
    def self.addresses(header, name)
      field = header[name] or return []
      field.field.respond_to?(:addresses) ? field.addresses.compact : []
    end
    private_class_method :addresses

    # @return [String]
    def self.author(header, sender)
      field = header['From']
      name = field.display_names.first if field&.field.respond_to?(:display_names)
      name || sender.first || 'The sender'
    end
    private_class_method :author

    # @param taken [Array<String>] addresses to leave out.
    # @return [Array<String>] the original's To and Cc.
    def self.others(header, taken)
      taken = taken.map(&:downcase)
      (addresses(header, 'To') + addresses(header, 'Cc')).uniq(&:downcase).reject { taken.include?(_1.downcase) }
    end
    private_class_method :others

    # @return [Array<String>] the original's +References+, else its
    #   +In-Reply-To+, as its sender wrote them.
    def self.chain(header)
      %w[References In-Reply-To].each do |name|
        ids = header.header[name]&.value.to_s.scan(/<([^<>\s]+)>/).flatten
        return ids unless ids.empty?
      end
      []
    end
    private_class_method :chain

    # As Thunderbird's own reply picks it: the first of the user's addresses
    # that To, then Cc, names, else the default of the folder's account.
    #
    # @return [Accounts::Identity, nil]
    def self.identity(header, folder_uri, accounts)
      mine = accounts.identities
      (addresses(header, 'To') + addresses(header, 'Cc')).each do |address|
        found = mine.find { _1.email.casecmp?(address) } and return found
      end
      accounts.identities_for(folder_uri).first
    end
    private_class_method :identity
  end
end
