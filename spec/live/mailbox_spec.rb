# frozen_string_literal: true

require 'tmpdir'
require_relative 'live_helper'
require_relative '../../dev/testbed'

# Mail that this machine's own Thunderbird downloaded and indexed, read while it
# still runs. The mail is in mail/*.eml.
#
# Not on a snap, which has a /tmp of its own and so can't open the profile there.
describe 'a mailbox the installed Thunderbird wrote',
         skip: LiveThunderbird::SNAP && "a snap can't open a profile in /tmp" do
  # @return [Hash{Symbol => Object}] what {Testbed.start} needs for a Flatpak.
  def confinement
    flatpak = LiveThunderbird::FLATPAK or return {}

    { command: flatpak.command, env: flatpak.env, profile_dir: "#{flatpak.dir(@home)}/profile" }
  end

  before(:context) do
    @home = Dir.mktmpdir('thunderbird-live-')
    inbox = %w[invoice lunch lunch-reply].map { File.binread("#{__dir__}/mail/#{_1}.eml") }
    account = Testbed::Account.new(address: 'alex@novak.example', name: 'Alex Novak', folders: { 'INBOX' => inbox })
    @testbed = Testbed.start(home: @home, account:, **confinement)
    profile = ThunderbirdDesktop::Profile.discover(profile_dir: @testbed.profile_dir)
    @reader = ThunderbirdDesktop.open(profile:, cache_dir: "#{@home}/snapshot")
  end

  after(:context) do
    @reader&.close
    @testbed&.stop
    FileUtils.rm_rf(@home)
  end

  it 'has every message in its index, and its search on' do
    health = @reader.health
    puts "Thunderbird #{health.thunderbird_version}, Gloda schema #{health.schemas[:mail]}, #{health.messages} messages"
    # Switched on, it is silent in prefs.js where on is the default, which a Flatpak keeps out of sight.
    setting = LiveThunderbird::FLATPAK ? :unknown : :on
    assert_equal [setting, :present, 3], [health.search_setting, health.index, health.messages]
    assert_equal 3, @reader.mail.stats.downloaded
    assert health.profile.mail_account?
  end

  it 'finds a message by its text' do
    hits = @reader.mail.search(query: 'kettle', limit: 5).hits
    assert_equal ['invoice-4471@kettle.example'], hits.map(&:id)
    hit = hits.first
    assert_equal 'Invoice 4471 – November', hit.subject
    assert_equal 'Petra Nováková <billing@kettle.example>', hit.from
    assert_equal 'Alex Novak <alex@novak.example>', hit.to
    assert_equal Time.utc(2026, 11, 30, 8, 15), hit.date
    assert_equal 'INBOX', hit.folder
  end

  it 'reads a message and its attachment' do
    message = @reader.mail.read('invoice-4471@kettle.example')
    assert_includes message.body, 'Dobrý deň, the invoice for the kettle is attached.'
    listed = message.attachments.map { [_1.name, _1.content_type] }
    assert_equal [['invoice-4471.pdf', 'application/pdf']], listed
    # From the message's stored copy, as Gloda keeps no attachment.
    assert_equal "%PDF-1.7\n%\xE2\xE3\xCF\xD3\n".b, @reader.mail.attachment(message.id, '1').bytes
  end

  it "finds a thread's reply under the subject without its Re:" do
    hits = @reader.mail.search(subject: 'lunch on friday', limit: 5).hits
    assert_equal %w[lunch-2@inbox.example lunch-1@lumo-studio.example], hits.map(&:id)
    assert_equal ['Lunch on Friday'], hits.map(&:subject).uniq
  end
end
