# frozen_string_literal: true

module ThunderbirdDesktop
  # Text from a caller, who may have read it from a pipe or a socket.
  module Utf8
    # @param value [String, nil] in any encoding; binary counts as UTF-8.
    # @return [String] valid UTF-8, with U+FFFD for what doesn't convert; +""+
    #   for +nil+.
    def self.of(value)
      text = value.to_s
      text = text.dup.force_encoding(Encoding::UTF_8) if text.encoding == Encoding::BINARY
      text.encode(Encoding::UTF_8, invalid: :replace, undef: :replace).scrub
    end
  end
end
