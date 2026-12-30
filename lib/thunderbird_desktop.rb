# frozen_string_literal: true

require 'logger'
require 'zeitwerk'

# Works with the Thunderbird on this computer: finds its profile, searches and
# reads its mail, contacts and calendars, and opens a draft in it for the user
# to review:
#
#   profile = ThunderbirdDesktop::Profile.discover   # => Profile, or nil without Thunderbird
#   reader  = ThunderbirdDesktop.open(profile:, cache_dir: '…/my-app')
#   hit     = reader.mail.search(query: 'invoice', limit: 10).hits.first
#   reader.mail.read(hit.id).body
#   reader.close
#
#   drafts = ThunderbirdDesktop::Drafts.new(profile:, outbox: 'my-app-outbox')
#   drafts.mail(to: ['a@example.com'], subject: 'Hi')
#   drafts.close
#
# A failure to expect is an {Error}, with a message for the user.
#
# It works on Thunderbird's own files and never on the network: no IMAP, SMTP or
# CalDAV. It never sends or imports anything and never changes Thunderbird's own
# data: {Drafts} opens a window, and the user does the rest.
#
# The text it returns is as the sender of a mail, or the organizer of an event,
# wrote it, with nothing cleaned out: it can hold terminal escape sequences,
# invisible characters and any other odd Unicode. Strip or escape them where you
# show it.
module ThunderbirdDesktop
  class << self
    # Where the library logs; by default warnings go to +$stderr+. A log line
    # never carries what somebody wrote: no query, address, subject or body.
    #
    # @return [Logger]
    attr_accessor :logger

    # @param profile [Profile] from {Profile.discover}.
    # @param cache_dir [String] a folder for copies of Thunderbird's databases, at
    #   best on the same filesystem, where they take no space. No other reader may
    #   use it at the same time.
    # @return [Reader] close it when done.
    def open(profile:, cache_dir:) = Reader.new(profile:, cache_dir:)
  end
  self.logger = Logger.new($stderr, level: Logger::WARN, progname: 'thunderbird_desktop')

  # @return [Zeitwerk::Loader]
  LOADER = Zeitwerk::Loader.for_gem
  # A program loads it by naming a class of it, which only its tests do.
  LOADER.do_not_eager_load(File.join(__dir__, 'thunderbird_desktop', 'testing'))
  LOADER.setup
  LOADER.eager_load
end
