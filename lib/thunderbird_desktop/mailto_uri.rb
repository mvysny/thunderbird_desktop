# frozen_string_literal: true

module ThunderbirdDesktop
  # Builds the percent-encoded +mailto:+ URI that opens a new mail in
  # Thunderbird. The URI *is* the injection surface — a naive concat lets an
  # attacker-authored body smuggle its own +&bcc=exfil@evil.com+ — so every
  # field value is percent-encoded before it joins the URI:
  #
  #   MailtoUri.build(to: ['a@x.com'], subject: 'Re: hi',
  #                   body: "Line 1\nLine 2 & more")
  #   # => "mailto:a@x.com?subject=Re%3A%20hi&body=Line%201%0ALine%202%20%26%20more"
  #
  # Multiple recipients ride comma-separated (the commas stay literal — they
  # delimit addresses; each address is encoded individually). Encoding a comma
  # inside one wouldn't help, as Thunderbird decodes it before it splits the
  # recipients, so an entry that isn't one bare address is refused.
  #
  # Immutable.
  module MailtoUri
    # Bytes kept literal; everything else — the structural +& ? = # %+, spaces,
    # newlines, and every non-ASCII byte — is percent-encoded. +@+ stays literal
    # so an address reads as +a@x.com+ (the confirmed-working shape), not
    # +a%40x.com+. Matched byte-wise (+/n+) so a multibyte body encodes cleanly.
    #
    # @return [Regexp]
    UNRESERVED = /[^A-Za-z0-9\-._~@]/n

    # @param to [Array<String>] bare recipient addresses (may be empty —
    #   the human then types the recipient in the opened window).
    # @param cc [Array<String>] bare Cc addresses.
    # @param bcc [Array<String>] bare Bcc addresses.
    # @param subject [String, nil] subject line, or +nil+ to omit.
    # @param body [String, nil] plain-text body, or +nil+ to omit.
    # @return [String] the +mailto:+ URI.
    # @raise [InvalidAddress]
    def self.build(to:, cc: [], bcc: [], subject: nil, body: nil)
      InvalidAddress.check([*to, *cc, *bcc])
      params = []
      params << "cc=#{encode_list(cc)}" unless cc.empty?
      params << "bcc=#{encode_list(bcc)}" unless bcc.empty?
      params << "subject=#{encode(subject)}" if subject && !subject.empty?
      params << "body=#{encode(body)}" if body && !body.empty?

      uri = "mailto:#{encode_list(to)}"
      params.empty? ? uri : "#{uri}?#{params.join('&')}"
    end

    # @param addrs [Array<String>]
    # @return [String] each address percent-encoded, joined by literal commas.
    def self.encode_list(addrs) = addrs.map { |a| encode(a) }.join(',')

    # Percent-encode one value byte-wise (uppercase hex).
    #
    # @param value [String]
    # @return [String]
    def self.encode(value)
      value.to_s.b.gsub(UNRESERVED) { |byte| format('%%%02X', byte.ord) }
    end
  end
end
