# frozen_string_literal: true

require 'logger'
require 'zeitwerk'

# Works with the Thunderbird on this computer: finds its profile, searches and
# reads its mail, contacts and calendars, and opens a draft in it for the user
# to review:
#
#   profile = ThunderbirdDesktop::Profile.discover   # => Profile, or nil without Thunderbird
#   gloda   = ThunderbirdDesktop::Gloda.new(gloda_path: profile.gloda_path, cache_dir: '…/mail')
#   mail    = ThunderbirdDesktop::Gloda::Mail.new(gloda:)
#   hit     = mail.search(query: 'invoice', limit: 10).first
#   mail.read(message_id: hit[:message_id])[:body]
#   gloda.close
#   gloda.delete_snapshot
#
# It works on Thunderbird's own files and never on the network: no IMAP, SMTP or
# CalDAV. It never sends or imports anything and never changes Thunderbird's own
# data: {Launcher} opens a window, and the user does the rest.
#
# What it returns is what the sender of a mail, or the organizer of an event,
# wrote: unsanitized, and possibly hostile.
module ThunderbirdDesktop
  class << self
    # Where the library logs; by default warnings go to +$stderr+. A log line
    # never carries what somebody wrote: no query, address, subject or body.
    #
    # @return [Logger]
    attr_accessor :logger
  end
  self.logger = Logger.new($stderr, level: Logger::WARN, progname: 'thunderbird_desktop')

  # @return [Zeitwerk::Loader]
  LOADER = Zeitwerk::Loader.for_gem
  LOADER.setup
  LOADER.eager_load
end
