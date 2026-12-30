# frozen_string_literal: true

module ThunderbirdDesktop
  # The message, or the forwarded mail inside it, has no attachment of that
  # number.
  class NoSuchAttachment < Error
    # @return [String, nil] the handle of the forwarded mail that lacks it;
    #   +nil+ for the message itself.
    attr_reader :within

    # @return [Array<Mailbox::AttachmentInfo, ForwardedMail::Attachment>] those it
    #   has, in the order they are numbered.
    attr_reader :attachments

    # @param message [String]
    # @param within [String, nil]
    # @param attachments [Array<Mailbox::AttachmentInfo, ForwardedMail::Attachment>]
    def initialize(message, within: nil, attachments: [])
      @within = within
      @attachments = attachments
      super(message)
    end
  end
end
