# frozen_string_literal: true

module ThunderbirdDesktop
  # Thunderbird's profile can't be used, or not told: the message names the
  # paths and the fix, which is the user's to make.
  class ProfileError < Error; end
end
