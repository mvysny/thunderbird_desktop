# frozen_string_literal: true

require 'tmpdir'
require 'fileutils'
require 'sqlite3'

describe ThunderbirdDesktop::Reader do
  # @param messages [Integer, nil] in the mail index; +nil+ for no index.
  # @param calendar [Boolean] whether there is a calendar store, with one event.
  def with_reader(messages: 2, calendar: true)
    Dir.mktmpdir do |dir|
      make_gloda(dir, messages) if messages
      make_calendar(dir) if calendar
      File.write(File.join(dir, 'compatibility.ini'), "[Compatibility]\nLastVersion=162.0_20261215/20261215\n")
      File.write(File.join(dir, 'prefs.js'), <<~JS)
        user_pref("mailnews.database.global.indexer.enabled", true);
        user_pref("mail.account.account1.identities", "id1,id2");
        user_pref("mail.account.account1.server", "server1");
        user_pref("mail.identity.id1.useremail", "me@example.com");
        user_pref("mail.identity.id2.useremail", "sales@example.com");
        user_pref("mail.server.server1.hostname", "x");
        user_pref("mail.server.server1.type", "imap");
        user_pref("mail.server.server1.userName", "me");
      JS
      reader = ThunderbirdDesktop.open(profile: ThunderbirdDesktop::Profile.new(dir:, variant: :override),
                                       cache_dir: File.join(dir, 'cache'))
      yield reader, dir
    ensure
      reader&.close
    end
  end

  def make_gloda(dir, messages)
    db = SQLite3::Database.new(File.join(dir, 'global-messages-db.sqlite'))
    db.execute_batch(<<~SQL)
      PRAGMA user_version = 30;
      CREATE TABLE messagesText_content(docid INTEGER PRIMARY KEY, c0body, c1subject, c2attachmentNames, c3author, c4recipients);
      CREATE TABLE messages(id INTEGER PRIMARY KEY, folderID INTEGER, date INTEGER, headerMessageID TEXT, deleted INTEGER, jsonAttributes TEXT);
      CREATE TABLE folderLocations(id INTEGER PRIMARY KEY, folderURI TEXT, dirtyStatus INTEGER, name TEXT, indexingPriority INTEGER);
      CREATE TABLE attributeDefinitions(id INTEGER PRIMARY KEY, attributeType INTEGER, extensionName TEXT, name TEXT, parameter BLOB);
      INSERT INTO folderLocations VALUES (1,'imap://me@x/INBOX',0,'INBOX',50);
    SQL
    messages.times do |i|
      db.execute('INSERT INTO messagesText_content VALUES (?,?,?,?,?,?)',
                 [i + 1, 'Hello', 'Plans', '', 'Jon <jon@x.example>', 'me@example.com'])
      db.execute('INSERT INTO messages VALUES (?,1,?,?,0,NULL)', [i + 1, (1_600_000_000 + i) * 1_000_000, "m#{i}@x"])
    end
    db.close
  end

  def make_calendar(dir)
    FileUtils.mkdir_p(File.join(dir, 'calendar-data'))
    db = SQLite3::Database.new(File.join(dir, 'calendar-data', 'local.sqlite'))
    db.execute_batch(<<~SQL)
      CREATE TABLE cal_calendar_schema_version(version INTEGER);
      INSERT INTO cal_calendar_schema_version VALUES (23);
      CREATE TABLE cal_events(cal_id TEXT, id TEXT, title TEXT, event_start INTEGER, event_end INTEGER,
        event_start_tz TEXT, event_end_tz TEXT, flags INTEGER, ical_status TEXT, recurrence_id INTEGER);
      CREATE TABLE cal_properties(item_id TEXT, key TEXT, value BLOB, recurrence_id INTEGER, recurrence_id_tz TEXT, cal_id TEXT);
      INSERT INTO cal_events VALUES ('c','e1','Standup',1600000000000000,1600001800000000,'UTC','UTC',0,'CONFIRMED',NULL);
    SQL
    db.close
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
       -> { reader.contacts.resolve('jon', limit: 1) }].each { |query| assert_raises(ThunderbirdDesktop::EmptyIndex, &query) }
    end
  end

  it 'reads mail, contacts and calendars, and deletes its copies when closed' do
    with_reader do |reader, dir|
      assert_equal 'Hello', reader.mail.read(reader.mail.search(query: 'plans', limit: 1).hits.first.id).body
      assert_equal ['jon@x.example'], reader.contacts.resolve('jon', limit: 5).map(&:address)
      assert_equal ['Standup'], reader.calendar.search(query: 'standup', limit: 5).map(&:title)
      copies = -> { Dir.glob(File.join(dir, 'cache', '**', '*.sqlite')) }
      assert_equal 2, copies.call.size
      reader.close
      assert_empty copies.call
      reader.close
      assert_equal 2, reader.health.messages, 'takes new copies if asked again'
    end
  end

  it "names the user's addresses for a folder" do
    with_reader do |reader, _|
      assert_equal %w[me@example.com sales@example.com],
                   reader.identities_for(['imap://me@x/INBOX', 'imap://me@x/Sent']).map(&:email)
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
      make_calendar(dir)
      assert_equal 1, reader.health.events
      assert_equal ['Standup'], reader.calendar.search(query: 'standup', limit: 5).map(&:title)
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
      [-> { reader.mail.search(query: 'x', limit: 1) }, -> { reader.calendar.event_count }].each do |query|
        assert_raises(ThunderbirdDesktop::UnreadableDatabase, &query)
      end
    end
  end
end
