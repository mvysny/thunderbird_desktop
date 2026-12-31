# frozen_string_literal: true

require 'tmpdir'
require 'fileutils'
require 'sqlite3'

describe ThunderbirdDesktop::Reader do
  # @param messages [Integer, nil] in the mail index; +nil+ for no index.
  # @param calendar [Boolean] whether there is a calendar store, with one event.
  def with_reader(messages: 2, calendar: true)
    Dir.mktmpdir do |dir|
      fake = ThunderbirdDesktop::Testing::FakeProfile.new(dir)
      messages&.times do |i|
        fake.mail(from: 'Jon <jon@x.example>', subject: 'Plans', body: 'Hello', id: "m#{i}@x",
                  date: Time.at(1_600_000_000 + i))
      end
      fake.event(title: 'Standup', start: Time.at(1_600_000_000), id: 'e1')
      File.delete(fake.profile.gloda_path) unless messages
      File.rename(fake.profile.calendar_local_db, File.join(dir, 'later.sqlite')) unless calendar
      reader = ThunderbirdDesktop.open(profile: fake.profile, cache_dir: File.join(dir, 'cache'))
      yield reader, dir
    ensure
      reader&.close
    end
  end

  # @return [Boolean] whether a copy of the mail index has been indexed.
  def indexed?(dir)
    Dir.glob(File.join(dir, 'cache', 'mail', '*', '*.sqlite')).any? do |path|
      SQLite3::Database.new(path) { |db| break db.get_first_value("SELECT count(*) FROM sqlite_master WHERE name = 'fts'") == 1 }
    end
  end

  it 'tells its health without indexing the mail' do
    with_reader do |reader, dir|
      health = reader.health
      assert_equal ['162.0', :on, :present, 2, Time.at(1_600_000_001), 1, { mail: 30, calendar: 23 }],
                   [health.thunderbird_version, health.search_setting, health.index, health.messages, health.newest,
                    health.events, health.schemas]
      refute indexed?(dir)
      reader.mail.search(query: 'plans', limit: 1)
      assert indexed?(dir)
    end
  end

  it 'tells an empty index from none' do
    with_reader(messages: 0) do |reader, _|
      health = reader.health
      assert_equal [:empty, 0, nil], [health.index, health.messages, health.newest]
    end
    with_reader(messages: nil, calendar: false) do |reader, _|
      health = reader.health
      assert_equal [:absent, 0, nil, 0, { mail: nil, calendar: nil }],
                   [health.index, health.messages, health.newest, health.events, health.schemas]
      [-> { reader.mail.search(query: 'x', limit: 1) }, -> { reader.mail.read('m0@x') }, -> { reader.mail.folders },
       -> { reader.contacts.search(query: 'jon', limit: 1) }].each { |query| assert_raises(ThunderbirdDesktop::EmptyIndex, &query) }
    end
  end

  it 'reads mail, contacts and calendars, and deletes its copies when closed' do
    with_reader do |reader, dir|
      SQLite3::Database.new(File.join(dir, 'abook.sqlite')) { |db| db.execute_batch(ThunderbirdDesktop::Testing::FakeProfile::BOOK_SCHEMA) }
      assert_equal 'Hello', reader.mail.read(reader.mail.search(query: 'plans', limit: 1).hits.first.id).body
      assert_equal ['jon@x.example'], reader.contacts.search(query: 'jon', limit: 5).hits.map(&:address)
      assert_equal ['Standup'], reader.calendar.search(query: 'standup', limit: 5).hits.map(&:title)
      copies = -> { Dir.glob(File.join(dir, 'cache', '**', '*.sqlite')) }
      assert_equal %w[abook.sqlite global-messages-db.sqlite local.sqlite], copies.call.map { File.basename(_1) }.sort
      reader.close
      assert_empty copies.call
      reader.close
      assert_equal 2, reader.health.messages, 'takes new copies if asked again'
    end
  end

  it "names the user's addresses for a folder" do
    with_reader do |reader, dir|
      prefs = File.join(dir, 'prefs.js')
      # Without a default account, which answers for a folder of no account.
      File.write(prefs, File.readlines(prefs).grep_v(/defaultaccount/).join + <<~JS)
        user_pref("mail.account.account1.identities", "id1,id2");
        user_pref("mail.identity.id2.useremail", "sales@example.com");
      JS
      account = 'imap://me%40example.com@imap.example.com'
      assert_equal %w[me@example.com sales@example.com],
                   reader.identities_for(["#{account}/INBOX", "#{account}/Sent"]).map(&:email)
      assert_empty reader.identities_for(['imap://other@y/INBOX'])
    end
  end

  it 'raises one kind of error for a calendar of an unknown shape' do
    with_reader do |reader, dir|
      SQLite3::Database.new(File.join(dir, 'calendar-data', 'local.sqlite')) { |db| db.execute('ALTER TABLE cal_events DROP COLUMN flags') }
      [-> { reader.calendar.search(query: 'x', limit: 1) }, -> { reader.calendar.read('c/e1') }].each do |query|
        assert_equal "can't read this version of Thunderbird's calendar (no such column: flags).",
                     assert_raises(ThunderbirdDesktop::UnsupportedSchema, &query).message
      end
    end
  end

  it "leaves the caller's own files in the cache folder" do
    with_reader do |reader, dir|
      theirs = %w[mail calendar/local].map { File.join(dir, 'cache', _1, 'theirs.txt') }
      theirs.each { |path| FileUtils.mkdir_p(File.dirname(path)) && File.write(path, 'x') }
      reader.health
      reader.close
      assert_equal theirs.sort, Dir.glob(File.join(dir, 'cache', '**', '*')).select { File.file?(_1) }.sort
    end
  end

  it 'sees a calendar store that Thunderbird creates later' do
    with_reader(calendar: false) do |reader, dir|
      assert_equal 0, reader.health.events
      File.rename(File.join(dir, 'later.sqlite'), File.join(dir, 'calendar-data', 'local.sqlite'))
      assert_equal 1, reader.health.events
      assert_equal ['Standup'], reader.calendar.search(query: 'standup', limit: 5).hits.map(&:title)
    end
  end

  it 'raises one kind of error for a damaged database' do
    with_reader do |reader, dir|
      Dir.glob(File.join(dir, '{,calendar-data/}*.sqlite')).each { File.binwrite(_1, 'garbage ' * 1000) }
      { 'mail index' => [-> { reader.mail.search(query: 'x', limit: 1) },
                         -> { reader.mail.read('m0@x') },
                         -> { reader.health }],
        'calendar' => [-> { reader.calendar.search(query: 'x', limit: 1) },
                       -> { reader.calendar.read('c/e1') }] }.each do |name, queries|
        queries.each do |query|
          assert_equal "can't read Thunderbird's #{name} (file is not a database).",
                       assert_raises(ThunderbirdDesktop::UnreadableDatabase, &query).message
        end
      end
    end
  end

  it "names the reason when a copy can't be written, not a busy Thunderbird" do
    { 'mail' => 'global-messages-db.sqlite', 'calendar' => 'local.sqlite' }.each do |view, name|
      with_reader do |reader, dir|
        reader.health
        copies = Dir.glob(File.join(dir, 'cache', view, '**', name))
        reader.close
        # A folder in the copy's place, which cp can't overwrite.
        copies.each { |copy| FileUtils.mkdir_p(File.join(copy, name)) }
        error = assert_raises(ThunderbirdDesktop::UnreadableDatabase) { reader.health }
        assert_match(/cp failed copying/, error.message)
      end
    end
  end

  it "raises one kind of error when the cache folder can't be written" do
    with_reader do |reader, dir|
      File.write(File.join(dir, 'cache'), 'a file in its place')
      [-> { reader.mail.search(query: 'x', limit: 1) }, -> { reader.calendar.event_count },
       -> { reader.calendar.unsearched_calendars }].each do |query|
        assert_raises(ThunderbirdDesktop::UnreadableDatabase, &query)
      end
    end
  end
end
