# frozen_string_literal: true

require 'mail'

module ThunderbirdDesktop
  # A forwarded email (a +message/rfc822+ attachment), taken apart. Gloda
  # indexes only the outer message, so this walks the bytes with the +mail+ gem,
  # which decodes the RFC 2047 headers and charsets:
  #
  #   fwd = ForwardedMail.parse(part.decoded)
  #   fwd.mail.subject                  # => "Application: junior developer"
  #   fwd.attachments.map(&:name)       # => ["Lea_Mäkinen_CV.docx"]
  #   fwd.attachments[0].part.decoded   # the CV's bytes
  #
  # == Implementation details
  #
  # The attachment list is what Gloda lists for the same mail at top level, so
  # the two levels agree. Thunderbird's C++ MIME code decides that, so the rule
  # in {.kind} is measured, not ported (+design/thunderbird.md+ § "Mail: the
  # Gloda index"): +spec/live/mailbox_spec.rb+ has Apple Mail's, Outlook's and
  # odd trees, each in a folder and forwarded, and compares the two lists.
  #
  # @!attribute [r] mail
  #   @return [::Mail::Message] for its headers
  # @!attribute [r] attachments
  #   @return [Array<ForwardedMail::Attachment>] in the order Gloda would list them
  # @!attribute [r] body_parts
  #   @return [Array<::Mail::Part>] the plain-text and HTML leaves shown as its
  #     text, in order
  class ForwardedMail < Data.define(:mail, :attachments, :body_parts)
    # Its parts are nested too deep to take apart, which no mail program does.
    class TooDeep < Error
      # @param message [String]
      def initialize(message = 'this email is nested too deep to be read.') = super
    end

    # One attachment of a forwarded email.
    #
    # @!attribute [r] part
    #   @return [::Mail::Part] its bytes via +part.decoded+
    # @!attribute [r] name
    #   @return [String] sender-authored; a nameless part is Gloda's
    #     +"Part 1.5"+, after its part path, and a nameless mail its
    #     +"ForwardedMessage.eml"+
    # @!attribute [r] content_type
    #   @return [String] lowercased, from the part's own header
    class Attachment < Data.define(:part, :name, :content_type); end

    # @param bytes [String] the +message/rfc822+ part's decoded body.
    # @return [ForwardedMail]
    # @raise [TooDeep]
    def self.parse(bytes)
      mail = ::Mail.new(bytes.b)
      leaves = leaves(mail)
      new(mail:, attachments: leaves.filter_map { |part, path, kind| attachment(part, path) if kind == :attachment },
          body_parts: leaves.filter_map { |part, _, kind| part if kind == :body })
    rescue SystemStackError # the mail gem recurses per level; how many fit depends on the caller's stack
      raise TooDeep
    end

    # @param mail [::Mail::Message]
    # @return [Array<Array(::Mail::Part, String, Symbol)>] every leaf, its
    #   part path and its {.kind}.
    def self.leaves(mail)
      out = []
      walk(mail, '1', related: false, alternative: false) { |part, path, kind| out << [part, path, kind] }
      out
    end
    private_class_method :leaves

    # @param part [::Mail::Part]
    # @param path [String]
    # @return [ForwardedMail::Attachment]
    def self.attachment(part, path)
      content_type = (part.mime_type || 'text/plain').downcase
      nameless = content_type == 'message/rfc822' ? 'ForwardedMessage.eml' : "Part #{path}"
      Attachment.new(part:, name: part.filename || nameless, content_type:)
    end
    private_class_method :attachment

    # Yields every leaf part with its Gloda-style part path (+"1.2.2"+:
    # the root is +1+) and its {.kind}.
    #
    # @param part [::Mail::Message, ::Mail::Part]
    # @param path [String]
    # @param related [Boolean] inside a +multipart/related+ subtree.
    # @param alternative [Boolean] a direct child of +multipart/alternative+.
    # @yieldparam leaf [::Mail::Part]
    # @yieldparam path [String]
    # @yieldparam kind [Symbol]
    # @return [void]
    def self.walk(part, path, related:, alternative:, &)
      return yield(part, path, kind(part, related:, alternative:)) unless part.multipart?

      part.parts.each_with_index do |child, i|
        walk(child, "#{path}.#{i + 1}", related: related || part.sub_type == 'related',
                                        alternative: part.sub_type == 'alternative', &)
      end
    end
    private_class_method :walk

    # Classifies a leaf the way Gloda's +attachmentInfos+ does:
    #
    #   related > [html, image by cid:]        # :body, :hidden
    #   mixed > [plain, pdf, csv by name only] # :body, :attachment, :attachment
    #   alternative > [plain, unnamed ics]     # :body, :hidden (an invitation)
    #   alternative > [plain, mixed > [html, named pdf, html]] # Apple Mail: the pdf is :attachment
    #
    # A file name, or +Content-Disposition: attachment+ alone, makes an
    # attachment anywhere but under +related+. An unnamed leaf that is not
    # text is one too (Gloda's "Part 1.5"), unless it is an +alternative+'s
    # rendition.
    #
    # @param part [::Mail::Part]
    # @param related [Boolean]
    # @param alternative [Boolean]
    # @return [Symbol] +:attachment+, +:body+ (text shown as the body) or
    #   +:hidden+.
    def self.kind(part, related:, alternative:)
      text = %w[text/plain text/html].include?(part.mime_type)
      return text ? :body : :hidden if related
      return :attachment if part.filename || part.content_disposition.to_s.downcase.start_with?('attachment')
      return :body if text

      alternative ? :hidden : :attachment
    end
    private_class_method :kind
  end
end
