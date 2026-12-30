# frozen_string_literal: true

module ThunderbirdDesktop
  # The message has no +Message-ID+, which is what finds its copy in the offline
  # store, and what a reply names it by.
  class NoMessageId < Error
    # @param message [String]
    def initialize(message = "this message has no Message-ID, so its stored copy can't be found.") = super
  end
end
