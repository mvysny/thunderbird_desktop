# frozen_string_literal: true

require 'mail'

module ThunderbirdDesktop
  # A forwarded email (a +message/rfc822+ attachment), taken apart. Gloda
  # indexes only the outer message, so this walks the bytes with the +mail+ gem,
  # which decodes the RFC 2047 headers and charsets:
  #
  #   fwd = ForwardedMail.parse(part.decoded)
  #   fwd.subject                       # => "Application: junior developer"
  #   fwd.attachments.map(&:name)       # => ["Lea_Mäkinen_CV.docx"]
  #   fwd.attachments[0].part.decoded   # the CV's bytes
  #
  # == Implementation details
  #
  # The attachment list is what Gloda lists for the same mail at top level, so
  # the two levels agree. Thunderbird's C++ MIME code decides that, so the rule
  # in {.kind} is measured, not ported (+design/thunderbird.md+ § "Mail: the
  # Gloda index", which also says where they still differ):
  # +spec/live/mailbox_spec.rb+ has Apple Mail's, Outlook's and odd trees, each
  # in a folder and forwarded, and compares the two lists.
  #
  # @!attribute [r] mail
  #   @return [::Mail::Message] for its headers, the {#subject} aside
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
    #     +"<subject>.eml"+ or +"ForwardedMessage.eml"+
    # @!attribute [r] content_type
    #   @return [String] lowercased, from the part's own header
    class Attachment < Data.define(:part, :name, :content_type); end

    # @return [Array<String>] the images that Thunderbird shows inside an HTML
    #   text; not TIFF or HEIC, which it lists as attachments.
    SHOWN_TYPES = %w[image/png image/x-png image/apng image/jpeg image/jpg image/pjpeg image/gif image/webp image/avif
                     image/bmp image/x-ms-bmp image/x-icon image/vnd.microsoft.icon image/svg+xml].freeze
    private_constant :SHOWN_TYPES

    # @return [Regexp] a tag's attribute that names a part.
    CID = /=\s*(?:["']\s*)?cid:([^"'\s>]+)/ni
    private_constant :CID

    # @param bytes [String] the +message/rfc822+ part's decoded body.
    # @return [ForwardedMail]
    # @raise [TooDeep]
    def self.parse(bytes)
      mail = ::Mail.new(bytes.b)
      leaves = leaves(mail)
      listed = leaves.select { |_, _, kind| kind == :attachment }
      new(mail:, attachments: listed.map { |part, path, _, named| attachment(part, path, named) },
          body_parts: leaves.filter_map { |part, _, kind| part if kind == :body })
    rescue SystemStackError # the mail gem recurses per level; how many fit depends on the caller's stack
      raise TooDeep
    end

    # The subject as valid UTF-8, whatever the sender put there. +mail.subject+ raises an
    # +Encoding::CompatibilityError+ for one that has an encoded word beside raw Latin-1:
    #
    #   # Subject: =?UTF-8?Q?Fakt=C3=BAra?= za \xE8aj
    #   fwd.subject  # => "Faktúra za \uFFFDaj"
    #
    # @return [String, nil] +nil+ if the mail has none.
    def subject
      raw = mail.header[:subject]&.value
      self.class.decode(raw) if raw
    end

    # @param mail [::Mail::Message]
    # @return [Array<Array(::Mail::Part, String, Symbol, Array<::Mail::Part>)>]
    #   as {.walk} yields them.
    def self.leaves(mail)
      out = []
      # Each multipart is split once and each HTML read once, however deep in others whose images are looked up.
      parts = Hash.new { |known, part| known[part] = MimeParts.of(part) }.compare_by_identity
      ids = Hash.new do |known, part|
        known[part] = part.multipart? ? parts[part].flat_map { known[_1] }.uniq : shown_ids(part)
      end.compare_by_identity
      walk(mail, '1', parts, ids, related: false, alternative: false, shown: false) { |*leaf| out << leaf }
      out
    end
    private_class_method :leaves

    # @param part [::Mail::Part]
    # @param path [String]
    # @param named [Array<::Mail::Part>] as in {.walk}.
    # @return [ForwardedMail::Attachment]
    def self.attachment(part, path, named)
      name_from = named.find { file_name(_1) } || part
      type_from = named.first.header[:content_disposition] ? named.first : name_from
      content_type = (type_from.mime_type || 'text/plain').downcase
      name = file_name(name_from) || (content_type == 'message/rfc822' ? mail_name(part) : "Part #{path}")
      Attachment.new(part:, name:, content_type:)
    end
    private_class_method :attachment

    # @param part [::Mail::Part]
    # @return [String, nil] +nil+ also for an empty one, as +filename=""+, and for
    #   a +Content-Location+, which the +mail+ gem takes for one.
    def self.file_name(part)
      name = part.filename
      return if %i[content_disposition content_type].none? { name_in?(part, _1) }

      name = part.header[:content_type]&.filename if name == ''
      name unless name == ''
    rescue EncodingError, TypeError # as in .decode_word, or an encoded word beside raw bytes
      name = Utf8.of(part.header[:content_disposition]&.value)[/filename\s*=\s*"?([^";]+)/i, 1]
      decode(name) if name
    end
    private_class_method :file_name

    # @param part [::Mail::Part]
    # @param header [Symbol]
    # @return [Boolean] whether that header has a file name; one that can't be parsed hasn't.
    def self.name_in?(part, header)
      field = part.header[header]
      field.respond_to?(:filename) && !field.filename.nil?
    end
    private_class_method :name_in?

    # Gloda's name for a forwarded mail without one: its subject's first line, but
    # only if the mail's own +Content-Type+ names a charset.
    #
    # @param part [::Mail::Part] a +message/rfc822+ one.
    # @return [String] +"Lunch on Friday.eml"+ or +"ForwardedMessage.eml"+.
    def self.mail_name(part)
      header = ::Mail.new(part.body.decoded.b).header
      subject = header.raw_source.b[/^Subject:(.*)$/i, 1] if header[:content_type]&.parameters&.[]('charset')
      return 'ForwardedMessage.eml' unless subject

      "#{decode(subject.strip).delete("\r\n")}.eml"
    rescue ::Mail::UnknownEncodingType
      'ForwardedMessage.eml'
    end
    private_class_method :mail_name

    # A header's text with its encoded words decoded, each on its own: one that the +mail+ gem
    # can't decode stays as sent, and spoils no other.
    #
    # @api private
    # @param raw [String] as sent.
    # @return [String] valid UTF-8.
    def self.decode(raw)
      # From the bytes, as a word may have some of its own charset unescaped: =?iso-8859-1?Q?Fakt\xFAra?=
      Utf8.of(::Mail::Encodings.collapse_adjacent_encodings(raw.b).map { decode_word(_1) }.join)
    end

    # @param text [String] with one encoded word at most, or several of one charset.
    # @return [String] valid UTF-8.
    def self.decode_word(text)
      Utf8.of(::Mail::Encodings.value_decode(text))
    rescue EncodingError, TypeError # a TypeError for =?internal?Q?Hi?=, an encoding that Ruby has but is nil
      Utf8.of(text)
    end
    private_class_method :decode_word

    # Yields every leaf part with its Gloda-style part path (+"1.2.2"+:
    # the root is +1+) and its {.kind}.
    #
    # @param part [::Mail::Message, ::Mail::Part]
    # @param path [String]
    # @param parts [Hash{::Mail::Message => Array<::Mail::Part>}] {MimeParts.of} each.
    # @param ids [Hash{::Mail::Message => Array<String>}] {.shown_ids} of each and of what is in it.
    # @param related [Boolean] inside a +multipart/related+ subtree.
    # @param alternative [Boolean] a direct child of +multipart/alternative+.
    # @param shown [Boolean] whether it is one of {.shown_images}.
    # @yieldparam leaf [::Mail::Part]
    # @yieldparam path [String]
    # @yieldparam kind [Symbol]
    # @yieldparam named [Array<::Mail::Part>] the parts that may name it: itself, or {.mac_parts}.
    # @return [void]
    def self.walk(part, path, parts, ids, related:, alternative:, shown:, &)
      return yield(part, path, kind(part, [part], related:, alternative:, shown:), [part]) unless part.multipart?

      file = MimeParts.mac_file(part, parts[part]) unless path == '1' # of a whole mail Gloda lists both parts
      if file
        named = mac_parts(part, *parts[part])
        return yield(file, path, kind(file, named, related:, alternative:, shown:), named)
      end

      images = part.sub_type == 'related' ? shown_images(part, parts, ids) : []
      related ||= part.sub_type == 'related'
      alternative = part.sub_type == 'alternative'
      parts[part].each_with_index do |child, i|
        walk(child, "#{path}.#{i + 1}", parts, ids, related:, alternative:, shown: images.include?(i), &)
      end
    end
    private_class_method :walk

    # The parts of a Mac's file, in the order in which Gloda looks for one with a
    # name, which gives the type too. If the outer one has a +Content-Disposition+,
    # the type is its own whichever has the name.
    #
    # @param double [::Mail::Part] a +multipart/appledouble+.
    # @param fork [::Mail::Part]
    # @param file [::Mail::Part]
    # @return [Array<::Mail::Part>]
    def self.mac_parts(double, fork, file)
      double.header[:content_disposition] ? [double, fork, file] : [double, file, fork]
    end
    private_class_method :mac_parts

    # The images that a +multipart/related+'s HTML shows, as +<img src="cid:logo@x">+
    # does the one with +Content-ID: <logo@x>+. Of two with one id it is the last.
    #
    # @param related [::Mail::Message, ::Mail::Part]
    # @param parts [Hash{::Mail::Message => Array<::Mail::Part>}] as in {.walk}.
    # @param ids [Hash{::Mail::Message => Array<String>}] as in {.walk}.
    # @return [Set<Integer>] their indexes among its parts.
    def self.shown_images(related, parts, ids)
      children = parts[related]
      images = children.each_with_index.select { |child, _| image?(child) }.to_h { |child, i| [content_id(child), i] }
      return Set.new if images.empty?

      start = related.content_type_parameters['start']
      root = start ? children.find { content_id(_1) == bare_id(start) } : children.first
      root ? ids[root].filter_map { images[_1] }.to_set : Set.new
    end
    private_class_method :shown_images

    # @param part [::Mail::Part] a leaf.
    # @return [Array<String>] the +Content-ID+s that its tags name, if it is an HTML; those in a comment don't count.
    def self.shown_ids(part)
      return [] unless part.mime_type == 'text/html'

      html = part.body.decoded.b.gsub(/<!--.*?(?:-->|\z)/mn, '')
      html.scan(/<[^>]*(?:>|\z)/n).flat_map { _1.scan(CID).flatten }.uniq
    rescue ::Mail::UnknownEncodingType
      []
    end
    private_class_method :shown_ids

    # @param part [::Mail::Part]
    # @return [Boolean] whether Thunderbird can show it inside an HTML text.
    def self.image?(part)
      type = part.mime_type.to_s.downcase
      type = MiniMime.lookup_by_filename(file_name(part).to_s)&.content_type if type == 'application/octet-stream'
      SHOWN_TYPES.include?(type)
    end
    private_class_method :image?

    # @param part [::Mail::Part]
    # @return [String, nil]
    def self.content_id(part) = bare_id(part.header[:content_id]&.value)
    private_class_method :content_id

    # @param id [String, nil]
    # @return [String, nil] without the angle brackets.
    def self.bare_id(id) = id&.b&.strip&.delete_prefix('<')&.delete_suffix('>')
    private_class_method :bare_id

    # Classifies a leaf the way Gloda's +attachmentInfos+ does:
    #
    #   related > [html, image by cid:, pdf]   # :body, :hidden, :attachment
    #   mixed > [plain, pdf, csv by name only] # :body, :attachment, :attachment
    #   mixed > [plain, appledouble > [applefile, xls]] # :body, :attachment (the xls)
    #   alternative > [plain, unnamed ics]     # :body, :hidden (an invitation)
    #   alternative > [plain, mixed > [html, named pdf, html]] # Apple Mail: the pdf is :attachment
    #
    # A file name, or +Content-Disposition: attachment+ alone, makes an
    # attachment of anything but an image that the HTML shows. An unnamed leaf that
    # is not text is one too (Gloda's "Part 1.5"), unless it is an +alternative+'s
    # rendition, or an image under +related+. One without a type is text.
    #
    # @param part [::Mail::Part]
    # @param named [Array<::Mail::Part>] as in {.walk}.
    # @param related [Boolean]
    # @param alternative [Boolean]
    # @param shown [Boolean]
    # @return [Symbol] +:attachment+, +:body+ (text shown as the body) or
    #   +:hidden+.
    def self.kind(part, named, related:, alternative:, shown:)
      return :hidden if shown

      return :attachment if named.any? { file_name(_1) || attached?(_1) }
      return :body if [nil, 'text/plain', 'text/html'].include?(part.mime_type)

      alternative || (related && part.mime_type.to_s.match?(%r{\A(?:image|text)/}i)) ? :hidden : :attachment
    end
    private_class_method :kind

    # @param part [::Mail::Part]
    # @return [Boolean] whether its +Content-Disposition+ says so.
    def self.attached?(part) = part.header[:content_disposition]&.value.to_s.b.match?(/\Aattachment/i)
    private_class_method :attached?
  end
end
