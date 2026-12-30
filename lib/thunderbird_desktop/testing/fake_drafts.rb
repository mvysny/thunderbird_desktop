# frozen_string_literal: true

module ThunderbirdDesktop
  module Testing
    # Stands in for {Drafts} in a test, and keeps what would have opened in
    # Thunderbird:
    #
    #   drafts = ThunderbirdDesktop::Testing::FakeDrafts.new
    #   MyApp.new(reader:, drafts:).answer(id)
    #   drafts.opened.map(&:class)  # => [FakeDrafts::OpenedReply]
    #   drafts.opened.last.to       # => ["mira@lumo.example"]
    #
    # It starts nothing and writes no file, but builds each draft as {Drafts} does,
    # so what it refuses raises here too, an {InvalidAddress} say.
    #
    # For the error of a computer without Thunderbird, take the real one:
    #
    #   Drafts.new(profile:, outbox: 'test', launcher: Launcher.new(thunderbird_bin: 'no-such-program'))
    class FakeDrafts
      # What {Drafts#mail} was called with.
      #
      # @!attribute [r] to
      #   @return [Array<String>]
      # @!attribute [r] cc
      #   @return [Array<String>]
      # @!attribute [r] bcc
      #   @return [Array<String>]
      # @!attribute [r] subject
      #   @return [String, nil]
      # @!attribute [r] body
      #   @return [String, nil]
      class OpenedMail < Data.define(:to, :cc, :bcc, :subject, :body); end

      # What {Drafts#reply} was called with, and what it took from the {Reply}.
      #
      # @!attribute [r] from
      #   @return [Accounts::Identity, nil]
      # @!attribute [r] to
      #   @return [Array<String>]
      # @!attribute [r] cc
      #   @return [Array<String>]
      # @!attribute [r] subject
      #   @return [String, nil]
      # @!attribute [r] thread
      #   @return [Array<String>] {Reply#thread}
      # @!attribute [r] body
      #   @return [String]
      class OpenedReply < Data.define(:from, :to, :cc, :subject, :thread, :body); end

      # What {Drafts#event} was called with.
      #
      # @!attribute [r] title
      #   @return [String]
      # @!attribute [r] start
      #   @return [Time]
      # @!attribute [r] finish
      #   @return [Time, nil]
      # @!attribute [r] all_day
      #   @return [Boolean]
      # @!attribute [r] location
      #   @return [String, nil]
      # @!attribute [r] description
      #   @return [String, nil]
      class OpenedEvent < Data.define(:title, :start, :finish, :all_day, :location, :description); end

      # @return [Array<OpenedMail, OpenedReply, OpenedEvent>] oldest first; {#close} keeps them.
      attr_reader :opened

      # @return [FakeDrafts]
      def initialize
        @opened = []
      end

      # @param to [Array<String>] this and the rest as {Drafts#mail}.
      # @param cc [Array<String>]
      # @param bcc [Array<String>]
      # @param subject [String, nil]
      # @param body [String, nil]
      # @return [void]
      # @raise [InvalidAddress]
      def mail(to: [], cc: [], bcc: [], subject: nil, body: nil)
        MailtoUri.build(to:, cc:, bcc:, subject:, body:)
        record(OpenedMail.new(to:, cc:, bcc:, subject:, body:))
      end

      # @param reply [Reply] this and the rest as {Drafts#reply}.
      # @param body [String]
      # @param from [Accounts::Identity, nil]
      # @param to [Array<String>]
      # @param cc [Array<String>]
      # @param subject [String, nil]
      # @return [void]
      # @raise [InvalidAddress]
      def reply(reply, body:, from: reply.from, to: reply.to, cc: reply.cc, subject: reply.subject)
        draft = { from:, to:, cc:, subject:, thread: reply.thread, body: }
        ReplyDraft.build(**draft)
        record(OpenedReply.new(**draft))
      end

      # @param title [String] this and the rest as {Drafts#event}.
      # @param start [Time]
      # @param finish [Time, nil]
      # @param all_day [Boolean]
      # @param location [String, nil]
      # @param description [String, nil]
      # @return [void]
      def event(title:, start:, finish: nil, all_day: false, location: nil, description: nil)
        draft = { title:, start:, finish:, all_day:, location:, description: }
        IcsEvent.build(**draft)
        record(OpenedEvent.new(**draft))
      end

      # Does nothing: there are no files to delete.
      #
      # @return [void]
      def close; end

      private

      # @param draft [OpenedMail, OpenedReply, OpenedEvent]
      # @return [void]
      def record(draft)
        @opened << draft
        nil
      end
    end
  end
end
