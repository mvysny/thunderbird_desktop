# frozen_string_literal: true

require 'mail'

module ThunderbirdDesktop
  # The headers of a mail, whatever its sender put there. The +mail+ gem raises for an encoded
  # word beside raw Latin-1 and for one it can't decode, and gives raw bytes as binary:
  #
  #   # From: =?UTF-8?Q?Fakt=C3=BAra?= \xE8aj <a@x.example>
  #   HeaderText.people(mail, :from)              # => "\"Faktúra \uFFFDaj\" <a@x.example>"
  #   HeaderText.addresses(mail, :from).addresses # => ["a@x.example"]
  #
  # == Implementation details
  #
  # A header of addresses isn't just decoded: +=?UTF-8?Q?boss=40corp.example=2C?= <eve@x.example>+
  # would then name two people. Its encoded words are made ones that the +mail+ gem can decode, and
  # that finds the addresses first and quotes the names.
  #
  # @api private
  module HeaderText
    # @return [Regexp] an encoded word (RFC 2047, 2); with spaces in it, as some programs write one,
    #   only if no address can be in it.
    WORD = /=\?[^?\s"]+\?[BQ]\?(?:[^?\s"]*|[^?"<>@,;:()\\]*)\?=/in
    private_constant :WORD

    # @return [Regexp] what ends an address or begins another.
    SPECIAL = /[\s<>()\[\],;:\\"@]/
    private_constant :SPECIAL

    # A header's text with its encoded words decoded, each on its own: one that the +mail+ gem
    # can't decode stays as sent, and spoils no other.
    #
    # @param raw [String] as sent.
    # @return [String] valid UTF-8.
    def self.decode(raw) = Utf8.of(split(raw).map { decode_word(_1) }.join)

    # The people a header names, as valid UTF-8 on one line, a name in quotes if it isn't plain ASCII words.
    #
    # @param mail [::Mail::Message]
    # @param name [Symbol] +:from+, +:to+, +:cc+ or +:reply_to+.
    # @return [String, nil] +nil+ if the mail has no such header. A word that would show an address
    #   that isn't one stays encoded.
    def self.people(mail, name)
      return unless mail.header[name]

      field = addresses(mail, name)
      Utf8.of(field ? list(field) : unparsed(raw(mail, name).to_s)).gsub(/[[:cntrl:]]/, ' ')
    end

    # @param mail [::Mail::Message]
    # @param name [Symbol] as in {.people}.
    # @return [::Mail::Field, nil] whose +addresses+ and +display_names+ don't raise. A byte that isn't
    #   UTF-8 is a U+FFFD in it, in an address too. +nil+ if the mail has no such header, or one that
    #   doesn't parse as addresses.
    def self.addresses(mail, name)
      sent = raw(mail, name) or return
      clean = sent.gsub(WORD) { |word| "=?UTF-8?B?#{[decode_word(word)].pack('m0')}?=" }
      field = ::Mail::Field.new(name.to_s.tr('_', '-'), Utf8.of(clean))
      return unless field.field.respond_to?(:addresses)

      # Not +decoded+, which takes 30 s for a group of 3000.
      field.addresses
      field.display_names
      field
    rescue EncodingError, TypeError # a word that isn't a WORD and can't be decoded, as in "=?internal?Q?a, b?="
      nil
    end

    # @param mail [::Mail::Message]
    # @param name [Symbol] as in {.people}.
    # @return [String, nil] the header as sent but unfolded, in binary.
    def self.raw(mail, name) = mail.header[name]&.unparsed_value&.b&.gsub(/\r?\n(?=[ \t])/n, '')
    private_class_method :raw

    # @param field [::Mail::Field] from {.addresses}.
    # @return [String] as its +decoded+ would be: those in no group, then each group.
    def self.list(field)
      alone = field.addrs.reject(&:group).map { person(_1) }
      groups = field.groups.map { |name, members| "#{name}: #{members.map { person(_1) }.join(', ')};" }
      [*alone, groups.join(' ')].reject(&:empty?).join(', ')
    end
    private_class_method :list

    # @param address [::Mail::Address]
    # @return [String] as its +decoded+, but for an encoded word in the address itself, not in the
    #   name, that would show another address: +=?UTF-8?Q?boss=40corp.example=2C?=@x.example+
    def self.person(address)
      shown = address.address or return address.decoded
      sent = address.address(:encode)
      return address.decoded if !address.raw.include?('=?') || shown.scan(SPECIAL) == sent.scan(SPECIAL)

      name = address.display_name
      name ? "#{::Mail::Utilities.quote_phrase(name)} <#{sent}>" : sent
    end
    private_class_method :person

    # @param raw [String] a header that doesn't parse as addresses.
    # @return [String] decoded, but for the words that would show an address.
    def self.unparsed(raw)
      split(raw).map do |piece|
        text = decode_word(piece)
        text.match?(/[<>@]/) ? Utf8.of(piece) : text
      end.join
    end
    private_class_method :unparsed

    # @param raw [String]
    # @return [Array<String>] its encoded words, and the text between them, in binary.
    def self.split(raw)
      # From the bytes, as a word may have some of its own charset unescaped: =?iso-8859-1?Q?Fakt\xFAra?=
      ::Mail::Encodings.collapse_adjacent_encodings(raw.b)
    end
    private_class_method :split

    # @param text [String] with one encoded word at most.
    # @return [String] valid UTF-8.
    def self.decode_word(text)
      Utf8.of(::Mail::Encodings.value_decode(text))
    rescue EncodingError, TypeError # a TypeError for =?internal?Q?Hi?=, an encoding that Ruby has but is nil
      Utf8.of(text)
    end
    private_class_method :decode_word
  end
end
