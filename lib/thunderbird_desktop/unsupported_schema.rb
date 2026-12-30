# frozen_string_literal: true

module ThunderbirdDesktop
  # One of Thunderbird's databases lacks a table or column a query needs: a
  # version of Thunderbird this gem doesn't know.
  class UnsupportedSchema < Error; end
end
