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
      return [] unless part.multipart? && part.boundary

      boundary = "(?:\\A|\\r?\\n)--#{Regexp.escape(part.boundary.b)}".b
      raw = part.body.raw_source.b
      raw = raw[0...raw.index(/#{boundary}--[ \t]*(?=\r?\n|\z)/n)]
      _preamble, *parts = raw.split(/#{boundary}[ \t]*(?=\r?\n|\z)/n, -1)
      parts.grep(/\n\r?(?:\n|\z)/n).map { ::Mail::Part.new(_1) }
    end
  end
end
