# frozen_string_literal: true

module ThunderbirdDesktop
  # Thunderbird's mail index is missing or holds no mail. An error, as "nothing
  # found" would claim something about mail that nobody could see.
  class EmptyIndex < Error
    # @param message [String]
    def initialize(message = "Thunderbird's mail index is empty: Thunderbird is still to build it, or " \
                             "#{Profile::INDEXING_SETTING} is off, as it is by default on Fedora.") = super
  end
end
