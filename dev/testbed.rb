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
# It writes only what Thunderbird takes as input: the preferences, and the mail,
# which a dovecot of its own serves. Thunderbird itself, headless, writes the
# stores this gem reads, so the specs test against those and not against our
# idea of them.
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
  class Account < Data.define(:address, :name, :folders)
  end

  # Returns once the mail is downloaded, indexed and committed.
  #
  # @param home [String] an empty folder, Thunderbird's home; the caller deletes it.
  # @param account [Account]
  # @return [Testbed]
  # @raise [RuntimeError] when dovecot or Thunderbird doesn't get there.
  def self.start(home:, account:) = new(home:, account:).tap(&:start)

  # @return [String]
  attr_reader :profile_dir

  # @param home [String]
  # @param account [Account]
  def initialize(home:, account:)
    @home = home
    @account = account
    @profile_dir = File.join(home, 'profile')
  end

  # @return [void]
  def start
    @dovecot = Dovecot.start(accounts: [@account])
    FileUtils.mkdir_p(@profile_dir)
    File.write(File.join(@profile_dir, 'user.js'), UserJs.render(account: @account, port: @dovecot.port))
    @session = Session.start(home: @home, profile_dir: @profile_dir)
    sync
    started = true
  ensure # not a rescue, which a SIGTERM's SignalException would pass
    stop unless started
  end

  # @return [void]
  def stop
    @session&.stop
  ensure
    @dovecot&.stop
  end

  private

  # @return [void]
  def sync
    counts = @account.folders.to_h { |folder, messages| ["#{@account.address}/#{folder}", messages.size] }
    # In UTF-8 whatever the locale, which a container has none of.
    script = File.read(File.join(__dir__, 'testbed', 'js', 'sync.js'), encoding: 'UTF-8')
    result = @session.execute(script, args: [Dovecot::PASSWORD, counts], timeout: 120)
    raise "Thunderbird didn't sync the mail: #{result['error']}" if result['error']
  end
end
