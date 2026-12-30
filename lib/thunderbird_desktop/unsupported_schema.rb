# frozen_string_literal: true

module ThunderbirdDesktop
  # One of Thunderbird's databases lacks a table or column a query needs, or has
  # something else in it: a version of Thunderbird this gem doesn't know.
  class UnsupportedSchema < Error; end
end
