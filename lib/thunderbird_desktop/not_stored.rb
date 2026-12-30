# frozen_string_literal: true

module ThunderbirdDesktop
  # The message is in the index, but its copy has left the offline store since
  # ({MessageStore#raw_message}).
  class NotStored < Error
    # @param message [String]
    def initialize(message = 'this message is no longer stored on this computer.') = super
  end
end
