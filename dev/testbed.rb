# frozen_string_literal: true

require 'fileutils'
require_relative 'testbed/dovecot'
require_relative 'testbed/marionette'
require_relative 'testbed/session'
require_relative 'testbed/user_js'

# A mailbox that a real Thunderbird wrote, for the live specs:
#
#   alex = Testbed::Account.new(address: 'alex@novak.example', name: 'Alex Novak', folders: { 'INBOX' => [eml, …] })
#   testbed = Testbed.start(home: '/tmp/some-empty-folder', account: alex)
#   ThunderbirdDesktop::Profile.discover(profile_dir: testbed.profile_dir)
#   testbed.stop
#
# It writes only what Thunderbird takes as input: the preferences, the mail,
# which a dovecot of its own serves, the events, as an +.ics+, and who to add to
# the address book. Thunderbird itself, headless, writes the stores this gem reads,
# so the specs test against those and not against our idea of them.
#
# Thunderbird keeps running until {#stop}, as it does when the gem is used.
class Testbed
  # An IMAP account.
  #
  # @!attribute [r] address
  #   @return [String] also its login
  # @!attribute [r] name
  #   @return [String] the user's
  # @!attribute [r] folders
  #   @return [Hash{String => Array<String>}] each folder's messages, oldest first
  # @!attribute [r] special_use
  #   @return [Hash{String => String}] how the server marks a folder, as
  #     +{ 'Kôš' => '\Trash', 'Junk' => '\Junk' }+. Thunderbird goes by the mark, and
  #     indexes neither of these until told ({Testbed#include_in_search}).
  class Account < Data.define(:address, :name, :folders, :special_use)
    # @param address [String]
    # @param name [String]
    # @param folders [Hash{String => Array<String>}]
    # @param special_use [Hash{String => String}]
    def initialize(address:, name:, folders:, special_use: {}) = super
  end

  # A calendar elsewhere that the user subscribed to.
  #
  # @!attribute [r] name
  #   @return [String]
  # @!attribute [r] ics
  #   @return [String] its events, as iCalendar text
  # @!attribute [r] offline
  #   @return [Boolean] whether its Offline Support is on; without it Thunderbird
  #     keeps the events in memory only.
  class NetworkCalendar < Data.define(:name, :ics, :offline); end

  # Returns once the mail is downloaded, indexed and committed, and the events are
  # in the calendars.
  #
  # @param home [String] an empty folder, Thunderbird's home; the caller deletes it.
  # @param account [Account]
  # @param options [Hash{Symbol => Object}] see {#initialize}.
  # @return [Testbed]
  # @raise [RuntimeError] when dovecot or Thunderbird doesn't get there.
  def self.start(home:, account:, **options) = new(home:, account:, **options).tap(&:start)

  # @return [String]
  attr_reader :profile_dir

  # @param home [String]
  # @param account [Account]
  # @param cards [Hash{String => String}] who is in the address book, a display name by address.
  # @param calendar [String, nil] iCalendar text, whose events go to the local
  #   calendar that every new profile has.
  # @param network_calendars [Array<NetworkCalendar>]
  # @param command [Array<String>] what starts Thunderbird, as +%w[flatpak run org.mozilla.thunderbird]+.
  # @param env [Hash{String => String}] what the command needs in its environment.
  # @param profile_dir [String] in +home+; a sandboxed Thunderbird doesn't see all of it.
  def initialize(home:, account:, cards: {}, calendar: nil, network_calendars: [], command: ['thunderbird'],
                 env: {}, profile_dir: File.join(home, 'profile'))
    @home = home
    @account = account
    @cards = cards
    @calendar = calendar
    @network_calendars = network_calendars
    @command = command
    @env = env
    @profile_dir = profile_dir
  end

  # @return [void]
  def start
    @dovecot = Dovecot.start(accounts: [@account])
    FileUtils.mkdir_p(@profile_dir)
    File.write(File.join(@profile_dir, 'user.js'), UserJs.render(account: @account, port: @dovecot.port))
    @session = Session.start(home: @home, profile_dir: @profile_dir, command: @command, env: @env)
    # First, as Gloda looks a person up while it indexes the mail.
    add_cards(@cards)
    sync
    run('add-events.js', @calendar) if @calendar
    @network_calendars.each { subscribe(_1) }
    started = true
  ensure # not a rescue, which a SIGTERM's SignalException would pass
    stop unless started
  end

  # Adds people to the address book, or renames them there. Gloda has a new name of
  # theirs once it commits, as after {#include_in_search}.
  #
  # @param cards [Hash{String => String}] a display name by address.
  # @return [void]
  # @raise [RuntimeError] when Thunderbird doesn't.
  def add_cards(cards) = run('add-cards.js', cards)

  # Adds a local address book with one card.
  #
  # @param name [String]
  # @param vcard [String]
  # @return [void]
  # @raise [RuntimeError] when Thunderbird doesn't.
  def add_book(name, vcard) = run('add-book.js', name, vcard)

  # Has Thunderbird index a folder it leaves out, as "Include messages in this
  # folder in Global Search results" in the folder's Properties does. Returns
  # once its mail is indexed and committed.
  #
  # @param folder [String] one of {Account#folders}.
  # @return [void]
  # @raise [RuntimeError] when Thunderbird doesn't get there.
  def include_in_search(folder) = sync(include: folder)

  # @return [void]
  def stop
    @session&.stop
  ensure
    @dovecot&.stop
  end

  private

  # @param include [String, nil] see {#include_in_search}.
  # @return [void]
  def sync(include: nil)
    counts = @account.folders.to_h { |folder, messages| ["#{@account.address}/#{folder}", messages.size] }
    included = include && "#{@account.address}/#{include}"
    run('sync.js', Dovecot::PASSWORD, counts, included)
  end

  # @param calendar [NetworkCalendar]
  # @return [void]
  def subscribe(calendar)
    # In the profile, as a sandboxed Thunderbird may see nothing else.
    file = File.join(@profile_dir, "#{calendar.name}.ics")
    File.write(file, calendar.ics)
    events = calendar.ics.scan(/^UID:.*/).uniq.size # an edited occurrence is part of its series
    run('subscribe.js', calendar.name, "file://#{file}", events, calendar.offline)
  end

  # @param script [String] a file in +testbed/js/+.
  # @param args [Array<Object>] its arguments, anything JSON can say.
  # @return [void]
  # @raise [RuntimeError] when it fails.
  def run(script, *args)
    # In UTF-8 whatever the locale, which a container has none of.
    source = File.read(File.join(__dir__, 'testbed', 'js', script), encoding: 'UTF-8')
    result = @session.execute(source, args:, timeout: 120)
    raise "#{script} failed in Thunderbird: #{result['error']}" if result['error']
  end
end
