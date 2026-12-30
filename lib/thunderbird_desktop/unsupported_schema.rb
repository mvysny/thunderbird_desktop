# frozen_string_literal: true

module ThunderbirdDesktop
  # One of Thunderbird's databases lacks a table or column a query needs, or has
  # something else in it: a version of Thunderbird this gem doesn't know.
  #
  # Raised by the query that needs it, never for an unknown version number
  # alone ({Reader::Health#schemas}): a new Thunderbird can raise the number
  # without touching what is read here, and refusing it would cut off its users
  # until this gem's next release.
  class UnsupportedSchema < Error
    # @param database [String] which one, e.g. +"mail index"+.
    # @param detail [String] what is wrong with it, e.g. an SQLite error's message.
    def initialize(database, detail)
      # SQLite's message goes on with the query, on lines of its own.
      reason = detail.lines.first.to_s.chomp.delete_suffix(':')
      super("can't read this version of Thunderbird's #{database} (#{reason}).")
    end
  end
end
