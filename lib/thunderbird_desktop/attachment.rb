# frozen_string_literal: true

module ThunderbirdDesktop
  # One attachment with its content, from {Mailbox#attachment}. For a
  # +message/rfc822+ one, {ForwardedMail.parse} takes +bytes+ apart.
  #
  # @!attribute [r] handle
  #   @return [String] what it was asked for by, e.g. +"2.1"+.
  # @!attribute [r] name
  #   @return [String] sender-authored; never a path to write to as it is.
  # @!attribute [r] content_type
  #   @return [String] lowercased, and only the sender's claim.
  # @!attribute [r] bytes
  #   @return [String] decoded: UTF-8 for a text part, with U+FFFD for a byte that
  #     doesn't fit the charset it names, binary otherwise. Also binary, as the
  #     sender wrote it, for a text that is neither in that charset nor in UTF-8.
  class Attachment < Data.define(:handle, :name, :content_type, :bytes); end
end
