# frozen_string_literal: true

require 'mail'

module ThunderbirdDesktop
  # Whom a reply to a stored message goes to, from which of the user's
  # addresses, and in which thread; {Drafts#reply} opens it:
  #
  #   reply = reader.mail.reply_to('plan-3@lumo.example', all: true)
  #   reply.from     # => #<data Identity email="me@example.com", name="Me Myself">, the address the mail reached
  #   reply.to       # => ["mira@lumo.example"], its Reply-To, else its From
  #   reply.cc       # => ["ilse@example.com"], everyone else it went to, but the user
  #   reply.skipped  # => [], whom {Drafts#reply} would refuse, so in neither of the two
  #   reply.subject  # => "Re: Plans"
  #   reply.thread   # => ["plan-1@lumo.example", "plan-2@example.com", "plan-3@lumo.example"]
  #   reply.author   # => "Mira Koskinen", for ReplyDraft.quote
  #   drafts.reply(from: reply.from, to: reply.to, cc: reply.cc, subject: reply.subject,
  #                thread: reply.thread, body: 'Thursday works.')
  #
  # **The addresses are unvetted.** Whoever sent the original chose them, a
  # +Reply-To+ that isn't its +From+ included, and wrote +subject+ and +author+:
  # check them, or show them to the user, before anything is sent. Only +thread+
  # is filtered, by {ReplyDraft.references}.
  #
  # @!attribute [r] from
  #   @return [Accounts::Identity, nil] +nil+ when no account sends from there
  # @!attribute [r] to
  #   @return [Array<String>] bare addresses; empty when the original names no
  #     usable one
  # @!attribute [r] cc
  #   @return [Array<String>] empty unless asked for +all+
  # @!attribute [r] skipped
  #   @return [Array<String>] the original's addresses that belong in +to+ or
  #     +cc+ but aren't one bare address ({InvalidAddress}), like +root+ or
  #     +"john.doe"@x.example+. Tell the user: the reply doesn't reach them.
  # @!attribute [r] subject
  #   @return [String]
  # @!attribute [r] thread
  #   @return [Array<String>] Message-IDs without brackets, oldest first, the
  #     original's own last
  # @!attribute [r] author
  #   @return [String] the original's display name, else its address
  # @!attribute [r] own
  #   @return [Boolean] see {#own?}
  class Reply < Data.define(:from, :to, :cc, :skipped, :subject, :thread, :author, :own)
    # @param id [String] a {Gloda::Mail::Hit}'s.
    # @param backend [Gloda::Mail]
    # @param profile [Profile] whose +prefs.js+ names the user's addresses, and
    #   whose offline store has the headers that Gloda doesn't keep.
    # @param all [Boolean] also address the original's other recipients.
    # @return [Reply, nil] +nil+ when there is no such message.
    # @raise [NotDownloaded]
    # @raise [NoMessageId]
    # @raise [NotStored]
    # @raise [MessageStore::Error] when the store can't be read.
    # @raise [Busy] as {Gloda#with_fresh_db}.
    def self.for(id, backend:, profile:, all: false)
      message = backend.read(id) or return
      raise NotDownloaded unless message.downloaded?

      raw = MessageStore.new(profile:).message(message)
      header = ::Mail.new(raw[/\A.*?\r?\n\r?\n/m] || raw)
      accounts = Accounts.read(profile)
      mine = accounts.identities.map { _1.email.downcase }
      sender = addresses(header, 'From')
      to = addresses(header, 'Reply-To').then { _1.empty? ? sender : _1 }
      cc = all ? others(header, to + mine) : []
      to, cc, skipped = usable(to, cc)
      new(from: identity(header, message.folder_uris.first, accounts), to:, cc:, skipped:,
          subject: "Re: #{message.subject}".strip,
          thread: ReplyDraft.references([*chain(header), message.id]),
          author: author(header, sender), own: sender.any? { mine.include?(_1.downcase) })
    end

    # Whether the user wrote the original, going by its +From+, which anyone can
    # forge. A reply to it goes to the user, and quotes to anyone added what the
    # user may have told only its recipients.
    #
    # @return [Boolean]
    def own? = own

    # @param header [::Mail::Message]
    # @param name [String]
    # @return [Array<String>] the header's addresses; none when it is absent or
    #   doesn't parse as addresses.
    def self.addresses(header, name)
      field = header[name] or return []
      field.field.respond_to?(:addresses) ? field.addresses.compact : []
    end
    private_class_method :addresses

    # One odd address must not keep the rest from an answer, so it is set aside.
    # A +Reply-To+ that is one isn't replaced by the +From+: the sender asked for
    # mail elsewhere.
    #
    # @param to [Array<String>]
    # @param cc [Array<String>]
    # @return [Array(Array<String>, Array<String>, Array<String>)] +to+, +cc+ and
    #   {#skipped}.
    def self.usable(to, cc)
      skipped = (to + cc).reject { InvalidAddress.bare?(_1) }
      [to - skipped, cc - skipped, skipped]
    end
    private_class_method :usable

    # @param header [::Mail::Message]
    # @param sender [Array<String>] its From addresses.
    # @return [String]
    def self.author(header, sender)
      field = header['From']
      name = field.display_names.first if field&.field.respond_to?(:display_names)
      name || sender.first || 'The sender'
    end
    private_class_method :author

    # @param header [::Mail::Message]
    # @param taken [Array<String>] addresses to leave out.
    # @return [Array<String>] the original's To and Cc.
    def self.others(header, taken)
      taken = taken.map(&:downcase)
      (addresses(header, 'To') + addresses(header, 'Cc')).uniq(&:downcase).reject { taken.include?(_1.downcase) }
    end
    private_class_method :others

    # @param header [::Mail::Message]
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
    # @param header [::Mail::Message]
    # @param folder_uri [String, nil]
    # @param accounts [Accounts]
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
