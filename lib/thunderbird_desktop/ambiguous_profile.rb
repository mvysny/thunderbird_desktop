# frozen_string_literal: true

module ThunderbirdDesktop
  # Several profiles could be the one in use. Give {Profile.discover} the right
  # one's +profile_dir:+.
  class AmbiguousProfile < ProfileError; end
end
