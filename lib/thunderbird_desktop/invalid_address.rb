# frozen_string_literal: true

module ThunderbirdDesktop
  # A recipient isn't one bare address. Thunderbird would read
  # +"a@x.example, eve@y.example"+ as two, one more than the caller sees.
  class InvalidAddress < Error
    # A quoted local part, +"a b"@x.example+, is refused too: nobody has one,
    # and it may hold a comma. So are +%+ and +=?+: Thunderbird decodes +%2C+ and
    # +=?utf-8?q?=2C?=+ inside an address to a comma before it splits the
    # recipients. A U+FFFD stands for a byte that couldn't be read, so the address
    # is another one.
    #
    # @return [Regexp]
    BARE = /\A(?!.*=\?)[^\s[:cntrl:]<>()\[\],;:\\"@%\uFFFD]+@[^\s[:cntrl:]<>()\[\],;:\\"@%\uFFFD]+\z/

    # @param address [String]
    # @return [Boolean] whether a draft may go to it.
    def self.bare?(address) = address.valid_encoding? && address.match?(BARE)

    # @param addresses [Array<String>]
    # @return [void]
    # @raise [InvalidAddress] for the first that isn't one.
    def self.check(addresses)
      bad = addresses.find { |address| !bare?(address) }
      raise new(bad) if bad
    end

    # @param address [String]
    def initialize(address)
      super("#{address.scrub.inspect} is not a single email address, like mira@lumo.example.")
    end
  end
end
