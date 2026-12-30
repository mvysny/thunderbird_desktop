# frozen_string_literal: true

module ThunderbirdDesktop
  # The message has no +Message-ID+, which is what a reply names it by and what
  # finds its copy in the offline store.
  class NoMessageId < Error
    # @param message [String]
    def initialize(message = 'this message has no Message-ID to thread a reply to.') = super
  end
end
