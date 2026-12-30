# frozen_string_literal: true

module ThunderbirdDesktop
  # The parts of a multipart mail as Thunderbird counts them, to find one by its number:
  #
  #   MimeParts.of(::Mail.new(raw))[2]  # Gloda's part "1.3"
  #
  # Not {::Mail::Message#parts}, which leaves out most empty parts, so that a
  # number after one is another part's. Thunderbird counts an empty part if an
  # empty line ends its headers, counts none without that line, and stops at the
  # closing boundary (+design/thunderbird.md+ § "Mail: the Gloda index").
  #
  # @api private
  module MimeParts
    # @param part [::Mail::Message, ::Mail::Part]
    # @return [Array<::Mail::Part>] empty when it isn't a multipart.
    def self.of(part)
      name = boundary(part) if part.multipart?
      return [] unless name

      delimiter = "(?:\\A|\\r?\\n)--#{Regexp.escape(name)}".b
      raw = source(part)
      raw = raw[0...raw.index(/#{delimiter}--[ \t\f\v]*(?=\r?\n|\z)/n)]
      _preamble, *parts = raw.split(/#{delimiter}[ \t\f\v]*(?=\r?\n|\z)/n, -1)
      parts.grep(/\n\r?(?:\n|\z)/n).map { ::Mail::Part.new(_1) }
    end

    # The file itself in a +multipart/appledouble+, which some of a Mac's mail
    # programs send for one: its second part, after an +application/applefile+
    # with what only a Mac needs. Thunderbird lists the two as one attachment,
    # under the multipart's number.
    #
    # @param part [::Mail::Message, ::Mail::Part]
    # @param parts [Array<::Mail::Part>] {.of} it.
    # @return [::Mail::Part, nil] +nil+ for another type, or when it isn't two parts.
    def self.mac_file(part, parts = of(part)) = (parts[1] if apple_double?(part) && parts.size == 2)

    # @param part [::Mail::Message, ::Mail::Part]
    # @return [Boolean]
    def self.apple_double?(part) = part.mime_type == 'multipart/appledouble'

    # A multipart's content as the sender wrote it. Not +part.body+, which raises
    # an +EncodingError+ for a boundary that isn't ASCII.
    #
    # @param part [::Mail::Message, ::Mail::Part]
    # @return [String] binary.
    def self.source(part) = part.raw_source.b.lstrip.split(/\r?\n[ \t]*\r?\n/n, 2)[1] || ''.b

    # @param part [::Mail::Message, ::Mail::Part]
    # @return [String, nil] binary; from the header's source if the +mail+ gem
    #   can't read that, as in Latin-1.
    def self.boundary(part)
      return part.boundary.b if part.boundary

      type = part.header.raw_source.b[/^Content-Type:.*(?:\n[ \t].*)*/ni]
      type&.slice(/;\s*boundary\s*=\s*("[^"]+"|[^\s;"]+)/ni, 1)&.delete('"')
    end
    private_class_method :boundary
  end
end
