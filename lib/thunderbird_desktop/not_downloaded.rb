# frozen_string_literal: true

module ThunderbirdDesktop
  # Thunderbird indexed the message from its headers alone, as it never
  # downloaded the body ({Gloda::Mail::Message#downloaded?}).
  class NotDownloaded < Error
    # @param message [String]
    def initialize(message = "Thunderbird has only this message's headers on this computer.") = super
  end
end
