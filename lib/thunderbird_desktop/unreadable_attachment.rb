# frozen_string_literal: true

module ThunderbirdDesktop
  # The attachment is listed, but its content isn't there to read.
  class UnreadableAttachment < Error
    # @return [Hash{Symbol => String}] each {#reason}, in words.
    REASONS = {
      encrypted: 'is encrypted.',
      online: 'is a link to an online file, not stored in the message.',
      detached: 'was detached or deleted in Thunderbird; only a placeholder is left in the message.',
      undecodable: "is in an encoding that can't be decoded.",
      too_deep: 'is an email nested too deep to be read.'
    }.freeze

    # @return [String] e.g. +"2.1"+, see {Mailbox#attachment}.
    attr_reader :handle

    # @return [Symbol] a key of {REASONS}.
    attr_reader :reason

    # @param handle [String]
    # @param reason [Symbol]
    def initialize(handle, reason)
      @handle = handle
      @reason = reason
      super("attachment #{handle} #{REASONS.fetch(reason)}")
    end
  end
end
