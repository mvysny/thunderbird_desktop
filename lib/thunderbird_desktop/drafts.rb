# frozen_string_literal: true

module ThunderbirdDesktop
  # Opens a new mail, a reply or an event in the user's Thunderbird, for them to
  # review: they send or save it, never this.
  #
  #   drafts = Drafts.new(profile:, outbox: 'my-app-outbox')
  #   drafts.mail(to: ['mira@lumo.example'], subject: 'Thursday', body: 'Does 10:00 work?')
  #   reply = reader.mail.reply_to(id)
  #   drafts.reply(reply, body: "It does.\n\n#{ReplyDraft.quote(text:, author: reply.author, date:)}")
  #   drafts.event(title: 'Planning', start: Time.new(2026, 11, 26, 10))
  #   drafts.close   # when the program exits
  #
  # Each call returns once Thunderbird is started, not when its window is open,
  # and raises {Launcher::Error} when it can't be started. Every value is escaped
  # for the format it joins, so none can add a recipient or a second event; whether
  # the recipients are the right ones is for the caller to check.
  #
  # A reply and an event go through a file, in a folder beside Thunderbird's data
  # ({Outbox}).
  class Drafts
    # @param profile [Profile] of the Thunderbird that will open the drafts.
    # @param outbox [String] the name of the folder for the files, which should
    #   say whose it is.
    # @param launcher [Launcher] test seam.
    def initialize(profile:, outbox:, launcher: Launcher.new(profile:))
      @outbox = Outbox.new(profile:, name: outbox)
      @launcher = launcher
    end

    # @param to [Array<String>] bare addresses; when empty, the user types one.
    # @param cc [Array<String>]
    # @param bcc [Array<String>]
    # @param subject [String, nil]
    # @param body [String, nil] plain text.
    # @return [void]
    # @raise [InvalidAddress]
    # @raise [Launcher::Error]
    def mail(to: [], cc: [], bcc: [], subject: nil, body: nil)
      @launcher.launch(MailtoUri.build(to:, cc:, bcc:, subject:, body:))
    end

    # Whatever isn't given comes from +reply+, whose addresses are unvetted:
    #
    #   drafts.reply(reply, body: 'Yes.')
    #   drafts.reply(reply, body: 'Yes.', to: ['mira@lumo.example'], cc: [])   # only to her
    #
    # @param reply [Reply] from {Mailbox#reply_to}.
    # @param body [String] plain text, the quote included ({ReplyDraft.quote}).
    # @param from [Accounts::Identity, nil] +nil+ leaves it to Thunderbird.
    # @param to [Array<String>] bare addresses; when empty, the user types one.
    # @param cc [Array<String>]
    # @param subject [String, nil]
    # @return [void]
    # @raise [InvalidAddress]
    # @raise [Launcher::Error]
    # @raise [Outbox::Error]
    def reply(reply, body:, from: reply.from, to: reply.to, cc: reply.cc, subject: reply.subject)
      eml = ReplyDraft.build(from:, to:, cc:, subject:, thread: reply.thread, body:)
      @launcher.launch(@outbox.stage(eml, 'eml'))
    end

    # @param title [String]
    # @param start [Time] of an all-day event, its first day.
    # @param finish [Time, nil] of an all-day event, its last day; +nil+ is an
    #   hour after +start+, or that one day.
    # @param all_day [Boolean]
    # @param location [String, nil]
    # @param description [String, nil]
    # @return [void]
    # @raise [Launcher::Error]
    # @raise [Outbox::Error]
    def event(title:, start:, finish: nil, all_day: false, location: nil, description: nil)
      @launcher.launch(@outbox.stage(IcsEvent.build(title:, start:, finish:, all_day:, location:, description:), 'ics'))
    end

    # Deletes the files it staged. When the program exits, not right after a
    # draft: Thunderbird reads the file seconds later ({Outbox}).
    #
    # @return [void]
    def close = @outbox.close
  end
end
