# frozen_string_literal: true

module ThunderbirdDesktop
  class Gloda
    # One attachment as Gloda indexed it: the +attachmentInfos+ attribute,
    # which Gloda stores in +messages.jsonAttributes+ as positional arrays:
    #
    #   ["invoice.pdf", "application/pdf", 1357206, "1.2", null, false]
    #    name           content_type       size     part   url   external
    #
    # Gloda's values beat the message's own headers: +name+ is already
    # RFC 2231 / encoded-word decoded, and +content_type+ is sniffed from the
    # file name where the part says +application/octet-stream+.
    #
    # @!attribute [r] name
    #   @return [String] sender-authored
    # @!attribute [r] content_type
    #   @return [String] lowercased
    # @!attribute [r] size
    #   @return [Integer] decoded bytes, but +-1+ when unknown and meaningless
    #     for a +message/rfc822+ part (+0+ on IMAP, an unrelated number on a
    #     local store); display it, never enforce it
    # @!attribute [r] part
    #   @return [String] MIME part number, Thunderbird numbering: root +"1"+,
    #     children +"1.1"+, +"1.2"+, …
    # @!attribute [r] external
    #   @return [Boolean] whether the bytes live at a remote URL, not in the
    #     message
    class Attachment < Data.define(:name, :content_type, :size, :part, :external)
      # @param entry [Array] one +attachmentInfos+ element.
      # @return [Gloda::Attachment]
      # @raise [NoMatchingPatternError] on a shape Gloda never wrote.
      def self.from_gloda(entry)
        entry => [String => name, String => content_type, Integer => size, String => part, _url, external]
        new(name:, content_type: content_type.downcase, size:, part:, external: external == true)
      end
    end
  end
end
