# frozen_string_literal: true

require 'tmpdir'
require 'sqlite3'

# The Gloda *service*: snapshot + FTS5 index + freshness + a current
# connection. Query behaviour lives in the view specs (gloda/mail_spec,
# contact_search_spec); here we test only the access the service provides.
describe ThunderbirdDesktop::Gloda do
  Gloda = ThunderbirdDesktop::Gloda unless defined?(Gloda)

  # Yields the index of a FakeProfile with +rows+ mails, and the profile, where
  # another mail moves the generation the freshness check reads.
  def with_gloda(rows: 1)
    Dir.mktmpdir do |dir|
      fake = ThunderbirdDesktop::Testing::FakeProfile.new(File.join(dir, 'profile'))
      rows.times { |i| fake.mail(from: 'a@x.example', subject: 'subj', body: "body #{i}") }
      gloda = Gloda.new(gloda_path: fake.profile.gloda_path, cache_dir: File.join(dir, 'cache'))
      yield gloda, fake
    ensure
      gloda&.close
    end
  end

  def add_message(fake) = fake.mail(from: 'eve@x.example', subject: 'Z', body: 'a zebra appeared')

  it "strips the literal undefined after an author's address, and keeps an address-book name" do
    assert_equal 'Undefined <u@x.example>', Gloda.strip_undefined('Undefined <u@x.example> undefined')
    assert_equal 'me@x.example', Gloda.strip_undefined('me@x.example')
    assert_equal 'Martin <m@x.example> Martin Vyšný', Gloda.strip_undefined('Martin <m@x.example> Martin Vyšný')
    assert_equal 'juha@x.example Juha Salo', Gloda.strip_undefined('juha@x.example Juha Salo')
    assert_nil Gloda.strip_undefined(nil)
  end

  it "strips everything after the recipients' last address" do
    assert_equal 'Mira <mira@lumo.example>, bob@x.example',
                 Gloda.strip_names('Mira <mira@lumo.example>, bob@x.example undefined undefined')
    # As Thunderbird 162 wrote it. The last two are in the mail's Cc and Bcc, the latter's name is an address.
    to = '"Koskinen, Mira" <mira@lumo.example>, Virtánen, Jana <jana@pottery.example>, tomas@garden.example'
    assert_equal to, Gloda.strip_names("#{to} Koskinen, Mira undefined undefined Ilse Berg noor@haddad.example")
    assert_equal 'undefined <u@x.example>', Gloda.strip_names('undefined <u@x.example> undefined')
    assert_equal 'Foo <foo>', Gloda.strip_names('Foo <foo> undefined')
    assert_equal 'Mira mira@lumo.example', Gloda.strip_names('Mira mira@lumo.example undefined b@old.example')
    ['bob@x.example', 'undisclosed-recipients:;', nil].each do |cell|
      assert_equal [cell], [Gloda.strip_names(cell)]
    end
  end

  it 'strips the names too when no recipient has an address' do
    # As Thunderbird 162 wrote it: of a Bcc alone, with Thunderbird's own To or without any.
    assert_equal 'undisclosed-recipients: ;',
                 Gloda.strip_names('undisclosed-recipients: ; Mira Koskinen noor@old.example')
    assert_equal 'Nezverejnení príjemcovia:;', Gloda.strip_names('Nezverejnení príjemcovia:; undefined')
    assert_equal '', Gloda.strip_names(' Mira Koskinen noor@old.example undefined')
    assert_equal '', Gloda.strip_names(' undefined')
  end

  it 'hides no recipient after an address that a word follows' do
    ['mira@lumo.example via List <list@x.example>', '"mira@lumo.example Lumo, Inc" <list@x.example>',
     'info@acme.example Acme, Inc <sales@acme.example>', '@mira @lumo <m@lumo.example>',
     '<victim@x.example> Victim, ceo@acme.example', 'mira@lumo.example Mira; ceo@acme.example',
     'mira@lumo.example <mira@lumo.example>', 'mira@lumo.example (Mira)', 'A > B <a@x.example>',
     'Bob 5" <b@x.example>', "'mira@lumo.example'", 'Team: mira@lumo.example', 'Team:;'].each do |first|
      to = "#{first}, bob@x.example"
      assert_equal to, Gloda.strip_names("#{to} undefined Bob Lee b@old.example")
    end
  end

  it 'hides no last recipient, however the header writes the address' do
    ["sean.o'brien@acme.example", "Seán <sean.o'brien@acme.example>", "'sean.o'brien@acme.example'",
     'bob@x.example (Bob Lee)', 'Bob < bob@x.example >', '"john..doe"@docomo.example',
     'Team: bob@x.example'].each do |last|
      to = "Mira <mira@lumo.example>, #{last}"
      assert_equal to, Gloda.strip_names("#{to} Mira Koskinen undefined b@old.example")
    end
  end

  it 'strips a hostile cell of any length at once' do
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    ['@', ':', ',', '<', '< ', ', ', ':a', '"', '('].each { |text| Gloda.strip_names("#{text * 60_000}@") }
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 5
  end

  it 'reports availability by the index file existing' do
    with_gloda { |gloda| assert gloda.available? }
    Dir.mktmpdir do |dir|
      absent = Gloda.new(gloda_path: File.join(dir, 'nope.sqlite'), cache_dir: File.join(dir, 'c'))
      refute absent.available?
      assert absent.empty?
      assert_raises(ThunderbirdDesktop::EmptyIndex) { absent.with_fresh_db { |db| db } }
    end
  end

  it 'yields a queryable connection, FTS-indexed when asked' do
    with_gloda(rows: 3) do |gloda|
      count = gloda.with_fresh_db { |db| db.get_first_value('SELECT count(*) FROM messages') }
      assert_equal 3, count
      assert_raises(ThunderbirdDesktop::UnsupportedSchema, 'not built before it is needed') do
        gloda.with_fresh_db { |db| db.execute('SELECT * FROM fts') }
      end
      hits = gloda.with_fresh_db(fts: true) do |db|
        db.get_first_value("SELECT count(*) FROM fts WHERE fts MATCH 'body'")
      end
      assert_equal 3, hits
    end
  end

  it 'rebuilds when the live Gloda generation moves (freshness)' do
    with_gloda(rows: 1) do |gloda, fake|
      assert_equal(1, gloda.with_fresh_db { |db| db.get_first_value('SELECT count(*) FROM messages') })

      add_message(fake)

      # a fresh with_fresh_db sees it (re-snapshot + reindex fired)
      assert_equal(2, gloda.with_fresh_db { |db| db.get_first_value('SELECT count(*) FROM messages') })
      zebras = lambda do
        gloda.with_fresh_db(fts: true) { |db| db.get_first_value("SELECT count(*) FROM fts WHERE fts MATCH 'zebra'") }
      end
      assert_equal 1, zebras.call
      add_message(fake)
      assert_equal 2, zebras.call, 'the new copy is indexed too'
    end
  end

  it 'keeps serving the older copy while Thunderbird is mid-write, even after a close' do
    with_gloda(rows: 1) do |gloda, fake|
      count = -> { gloda.with_fresh_db { |db| db.get_first_value('SELECT count(*) FROM messages') } }
      assert_equal 1, count.call

      add_message(fake)
      journal = "#{fake.profile.gloda_path}-journal"
      File.write(journal, '')
      assert_equal 1, count.call, 'busy → the older copy answers'
      gloda.close
      assert_equal 1, count.call, 'busy after a close → the older copy reopens'

      File.delete(journal)
      assert_equal 2, count.call
    end
  end

  # P_shared_locked, asserted on the *outcome* rather than on a schedule: a
  # reader parks inside its block while a second caller tries to rebuild. Drop
  # the lock and the rebuild's #close lands on the handle the reader is still
  # holding, so its query raises on a closed database. Under the lock the
  # rebuild cannot start at all, which is what the join-timeout proves.
  it 'holds the lock across the block, so a rebuild cannot close a live reader' do
    with_gloda(rows: 1) do |gloda, fake|
      held = Queue.new
      release = Queue.new
      outcome = nil

      reader = Thread.new do
        gloda.with_fresh_db do |db|
          held << :ready
          release.pop
          outcome = db.get_first_value('SELECT count(*) FROM messages')
        rescue SQLite3::Exception => e
          outcome = e
        end
      end

      held.pop
      add_message(fake) # move the generation, so the next call must rebuild
      rebuilder = Thread.new { gloda.with_fresh_db { |db| db.get_first_value('SELECT count(*) FROM messages') } }
      refute rebuilder.join(0.3), 'rebuild ran while a reader held the connection'
      release << :go
      [reader, rebuilder].each(&:join)

      assert_equal 1, outcome, "reader saw #{outcome.inspect} instead of its snapshot's row count"
    end
  end

  it "says so when Thunderbird's index has another shape than this gem knows" do
    with_gloda do |gloda|
      err = assert_raises(ThunderbirdDesktop::UnsupportedSchema) { gloda.with_fresh_db { |db| db.execute('SELECT gone FROM messages') } }
      assert_equal "can't read this version of Thunderbird's mail index (no such column: gone).", err.message
    end
  end

  it 'takes a body for cut at the cap in UTF-16 units, or just below it, as the newlines at its end are gone' do
    cap = described_class::PART_CAP
    ['x' * (cap - 2), 'š' * cap, '🙂' * (cap / 2)].each { assert described_class.cut?(_1), _1[0] }
    ['x' * (cap - 3), '🙂' * (cap / 2 - 2), ''].each { refute described_class.cut?(_1), _1[0] }
  end

  it 'deletes its copy on request, and takes a new one if asked again' do
    with_gloda do |gloda, fake|
      gloda.with_fresh_db { |db| db }
      copies = Dir.glob(File.join(File.dirname(fake.profile.dir), '**', '{a,b}', 'global-messages-db.sqlite'))
      refute_empty copies
      gloda.close
      assert File.exist?(copies.first), 'a plain close keeps it'
      gloda.delete_snapshot
      refute File.exist?(copies.first)
      refute gloda.empty?
    end
  end

  it 'reopens after a co-owner closes, rather than failing' do
    with_gloda(rows: 2) do |gloda|
      assert_equal(2, gloda.with_fresh_db { |db| db.get_first_value('SELECT count(*) FROM messages') })
      gloda.close # what one user of it does while another still holds it
      assert_equal(2, gloda.with_fresh_db { |db| db.get_first_value('SELECT count(*) FROM messages') })
      hits = gloda.with_fresh_db(fts: true) do |db|
        db.get_first_value("SELECT count(*) FROM fts WHERE fts MATCH 'body'")
      end
      assert_equal 2, hits
    end
  end

  it 'answers a block of queries from one copy' do
    with_gloda(rows: 1) do |gloda, fake|
      count = -> { gloda.with_fresh_db { |db| db.get_first_value('SELECT count(*) FROM messages') } }
      gloda.on_one_copy do
        assert_equal 1, count.call
        add_message(fake)
        assert_equal 1, count.call
        assert_equal 1, gloda.on_one_copy(&count), 'nor does a block inside it renew the copy'
        assert_equal 1, count.call
      end
      assert_equal 2, count.call

      assert_raises(IOError) { gloda.on_one_copy { raise IOError } }
      add_message(fake)
      assert_equal 3, count.call, 'a block that raised holds no copy either'
    end
  end
end
