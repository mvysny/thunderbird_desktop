# frozen_string_literal: true

require_relative 'live_helper'

# This machine's own Thunderbird, started for the first time. It checks what
# depends on who built and packaged it: that it starts, where its profile goes,
# whether its search is on, and that its empty index has every table and column
# the queries use. No mail is involved.
describe 'a first start of the installed Thunderbird' do
  include LiveThunderbird

  # @return [Symbol] what a new profile's search setting is.
  def search_default
    # On, but its program's folder has another path outside of the sandbox.
    return :unknown if LiveThunderbird::FLATPAK

    # Fedora ships the search off, and says so only in the program's folder.
    File.file?('/usr/lib64/thunderbird/defaults/pref/all-redhat.js') ? :off : :on
  end

  it 'gives a profile this gem finds and can read' do
    profile = first_start
    assert_equal search_default, profile.gloda_setting
    refute profile.mail_account?

    reader = ThunderbirdDesktop.open(profile:, cache_dir:)
    health = wait_for('settled index') do
      reader.health
    rescue ThunderbirdDesktop::Busy, ThunderbirdDesktop::UnsupportedSchema
      nil # its tables are still being made
    end
    puts "Thunderbird #{health.thunderbird_version}, #{profile.variant} root, search #{health.search_setting}, " \
         "Gloda schema #{health.schemas[:mail]}, calendar schema #{health.schemas[:calendar] || 'none yet'}"
    assert_equal [:empty, 0, 0], [health.index, health.messages, health.events]
    assert_raises(ThunderbirdDesktop::EmptyIndex) { reader.mail.search(query: 'invoice', limit: 5) }
    assert_raises(ThunderbirdDesktop::EmptyIndex) { reader.contacts.search(query: 'jon', limit: 5) }
    assert_nil reader.contacts.domains_sent_to(['example.com'])
    assert_nil reader.mail.read('nobody@example.com')
    reader.mail.folders
    reader.close

    # Below the EmptyIndex, for the columns the queries name.
    gloda = ThunderbirdDesktop::Gloda.new(gloda_path: profile.gloda_path, cache_dir:)
    mail = ThunderbirdDesktop::Gloda::Mail.new(gloda:)
    assert_empty mail.search(query: 'invoice', limit: 5, from: 'a', to: 'b', subject: 'c', after: Time.at(0),
                             before: Time.now)
    assert_empty mail.search(query: '', limit: 5)
    gloda.close
  end
end
