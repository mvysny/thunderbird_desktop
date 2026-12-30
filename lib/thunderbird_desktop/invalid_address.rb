# frozen_string_literal: true

module ThunderbirdDesktop
  # A recipient isn't one bare address. Thunderbird would read
  # +"a@x.example, eve@y.example"+ as two, one more than the caller sees.
  class InvalidAddress < Error
    # A quoted local part, +"a b"@x.example+, is refused too: nobody has one,
    # and it may hold a comma.
    #
    # @return [Regexp]
    BARE = /\A[^\s[:cntrl:]<>()\[\],;:\\"@]+@[^\s[:cntrl:]<>()\[\],;:\\"@]+\z/

    # @param addresses [Array<String>]
    # @return [void]
    # @raise [InvalidAddress] for the first that isn't one.
    def self.check(addresses)
      bad = addresses.find { |address| !address.valid_encoding? || !address.match?(BARE) }
      raise new(bad) if bad
    end

    # @param address [String]
    def initialize(address)
      super("#{address.scrub.inspect} is not a single email address, like mira@lumo.example.")
    end
  end
end
