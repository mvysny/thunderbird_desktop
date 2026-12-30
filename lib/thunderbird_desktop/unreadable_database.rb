# frozen_string_literal: true

module ThunderbirdDesktop
  # One of Thunderbird's databases couldn't be copied or queried, whatever its
  # version ({UnsupportedSchema}): it is damaged, the disk is full, or the cache
  # folder can't be written.
  class UnreadableDatabase < Error
    # @param database [String] which one, e.g. +"mail index"+.
    # @param cause [SQLite3::Exception, SystemCallError, DatabaseSnapshot::CopyFailed]
    def initialize(database, cause)
      # SQLite's message goes on with the query, on lines of its own.
      super("can't read Thunderbird's #{database} (#{cause.message.lines.first.to_s.chomp.delete_suffix(':')}).")
    end
  end
end
