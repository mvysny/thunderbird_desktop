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

  # @param path [String] a database, which Thunderbird may hold locked.
  # @return [Hash{String => Array<String>}] table => its columns.
  def columns(path)
    dir = File.join(cache_dir, 'columns', File.basename(path))
    copy = ThunderbirdDesktop::DatabaseSnapshot.new(source: path, dir:)
    copy.refresh
    SQLite3::Database.new(copy.path) do |db|
      rows = db.execute(<<~SQL)
        SELECT m.name, c.name FROM sqlite_master m, pragma_table_info(m.name) c
        WHERE m.type = 'table' AND m.sql NOT LIKE 'CREATE VIRTUAL%'
      SQL
      return rows.group_by(&:first).transform_values { |found| found.map(&:last) }
    end
  rescue ThunderbirdDesktop::Busy
    {}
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

    fake = ThunderbirdDesktop::Testing::FakeProfile.new(File.join(cache_dir, 'fake')).profile
    wait_for('calendar store') { File.file?(profile.calendar_local_db) }
    %i[gloda_path calendar_local_db].each do |store|
      real = wait_for("tables of #{store}") { columns(profile.public_send(store)).then { _1 unless _1.empty? } }
      invented = columns(fake.public_send(store)).to_h { |table, names| [table, names - real.fetch(table, [])] }
      assert_empty invented.reject { |_, names| names.empty? }, "FakeProfile's #{store} has columns Thunderbird's lacks"
    end
  end
end
