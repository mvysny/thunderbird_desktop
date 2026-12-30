# frozen_string_literal: true

module ThunderbirdDesktop
  # Thunderbird kept writing to a database through every try to copy it, and
  # there is no older copy to answer from ({DatabaseSnapshot}).
  class Busy < Error
    # @param message [String]
    def initialize(message = 'Thunderbird is busy writing to its database; please wait for Thunderbird to settle down ' \
                             'and try again, or restart Thunderbird if this is taking too much time.') = super
  end
end
