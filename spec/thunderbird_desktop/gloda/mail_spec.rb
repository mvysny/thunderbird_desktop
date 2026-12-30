# frozen_string_literal: true

require 'tmpdir'
require 'sqlite3'
require 'json'

describe ThunderbirdDesktop::Gloda::Mail do
  Gloda = ThunderbirdDesktop::Gloda unless defined?(Gloda)
  # Not +Mail+: a top-level constant of that name would replace the mail gem.
  GlodaMail = ThunderbirdDesktop::Gloda::Mail

  D1 = Time.at(1_600_000_000)
  D2 = Time.at(1_600_100_000)
  D3 = Time.at(1_600_200_000)
  D4 = Time.at(1_600_300_000)

  # A fixture Gloda DB mirroring the real schema, with a Gmail-style duplicate
  # (same Message-ID in INBOX + All Mail), a deleted row, and a header-less row.
  # attachmentInfos sits at id 7, not the 51 seen live: ids are per profile.
  def make_gloda(dir)
    path = File.join(dir, 'global-messages-db.sqlite')
    db = SQLite3::Database.new(path)
    db.execute_batch(<<~SQL)
      CREATE TABLE messagesText_content(
        docid INTEGER PRIMARY KEY,
        c0body, c1subject, c2attachmentNames, c3author, c4recipients);
      CREATE TABLE messages(
        id INTEGER PRIMARY KEY, folderID INTEGER, date INTEGER,
        headerMessageID TEXT, deleted INTEGER, jsonAttributes TEXT);
      CREATE TABLE attributeDefinitions(
        id INTEGER PRIMARY KEY, attributeType INTEGER, extensionName TEXT,
        name TEXT, parameter BLOB);
      INSERT INTO attributeDefinitions VALUES (6,0,'built-in','attachmentTypes',NULL);
      INSERT INTO attributeDefinitions VALUES (7,0,'built-in','attachmentInfos',NULL);
      CREATE TABLE folderLocations(
        id INTEGER PRIMARY KEY, folderURI TEXT, dirtyStatus INTEGER,
        name TEXT, indexingPriority INTEGER);
      INSERT INTO folderLocations VALUES (1,'imap://me@x/INBOX',0,'INBOX',50);
      INSERT INTO folderLocations VALUES (2,'imap://me@x/[Gmail]/All Mail',0,'All Mail',20);
    SQL
    text = db.prepare('INSERT INTO messagesText_content VALUES (?,?,?,?,?,?)')
    msg  = db.prepare('INSERT INTO messages(id, folderID, date, headerMessageID, deleted) VALUES (?,?,?,?,?)')

    # docid 1 + its All-Mail duplicate (docid 2), same Message-ID <a@x>
    text.execute(1, 'Please find the invoice attached', 'Invoice 2024', 'invoice.pdf',
                 'Alice <alice@example.com>', 'me@example.com')
    msg.execute(1, 1, D1.to_i * 1_000_000, '<a@x>', 0)
    text.execute(2, 'Please find the invoice attached', 'Invoice 2024', 'invoice.pdf',
                 'Alice <alice@example.com>', 'me@example.com')
    msg.execute(2, 2, D1.to_i * 1_000_000, '<a@x>', 0)
    # docid 3: unrelated
    # Gloda's literal "undefined" after every address but the owner's
    text.execute(3, 'lunch plans tomorrow', 'Lunch', '', 'Bob <bob@example.com> undefined',
                 'me@example.com undefined, Undefined Smith <smith@example.com> undefined')
    msg.execute(3, 1, D2.to_i * 1_000_000, '<b@x>', 0)
    # docid 4: deleted (must never surface)
    text.execute(4, 'secret invoice deleted stuff', 'Old', '', 'Carol', 'me@example.com')
    msg.execute(4, 1, D3.to_i * 1_000_000, '<c@x>', 1)
    # docid 5: header-less → gloda:5 handle
    text.execute(5, 'another invoice with no header id', 'NoID', '', 'Dave', 'me@example.com')
    msg.execute(5, 1, D4.to_i * 1_000_000, '', 0)
    # docid 6 + 7: <e@x>, headers only in INBOX (body and attachment names
    # NULL, as Gloda leaves a message it never saw the body of), downloaded
    # in All Mail
    text.execute(6, nil, 'Quarterly report', nil, 'Erin', 'me@example.com')
    msg.execute(6, 1, D1.to_i * 1_000_000, '<e@x>', 0)
    text.execute(7, 'the report is attached', 'Quarterly report', 'report.pdf', 'Erin', 'me@example.com')
    msg.execute(7, 2, D1.to_i * 1_000_000, '<e@x>', 0)
    # docid 8: <f@x>, headers only and nowhere else
    text.execute(8, nil, 'Photos', nil, 'Frank', 'me@example.com')
    msg.execute(8, 1, D1.to_i * 1_000_000, '<f@x>', 0)

    db.execute('UPDATE messages SET jsonAttributes = ? WHERE id = 1',
               [JSON.generate('7' => [['invoice.pdf', 'Application/PDF', 84_000, '1.2', nil, false],
                                      ['logo.png', 'image/png', -1, '1.1.2', nil, false]])])
    [text, msg].each(&:close)
    db.close
    path
  end

  # Yields a Gloda::Mail over the fixture; the underlying Gloda is closed after.
  def with_mail
    Dir.mktmpdir do |dir|
      gloda = Gloda.new(gloda_path: make_gloda(dir), cache_dir: File.join(dir, 'cache'))
      begin
        yield GlodaMail.new(gloda: gloda), dir
      ensure
        gloda.close
      end
    end
  end

  it 'dedups Gmail label duplicates by Message-ID' do
    with_mail do |mail|
      hits = mail.search(query: 'invoice', limit: 10)
      ids = hits.map(&:id)
      assert_equal 1, ids.count('<a@x>'), 'the All-Mail duplicate is collapsed'
      assert_includes ids, 'gloda:5', 'header-less message gets a gloda: handle'
    end
  end

  it 'shows a deduped hit from the copy whose body was downloaded' do
    with_mail do |mail|
      # Both <e@x> copies match on the subject; the headers-only one, a
      # shorter document, outranks the other.
      hits = mail.search(query: 'quarterly', limit: 10)

      assert_equal(['<e@x>'], hits.map(&:id))
      assert_equal '[Gmail]/All Mail', hits.first.folder
      assert_includes hits.first.snippet, 'attached'

      listed = mail.search(query: '', limit: 10, subject: 'Quarterly').first
      assert_equal '[Gmail]/All Mail', listed.folder
      assert_equal 'the report is attached', listed.snippet
    end
  end

  it 'ORs query words (recall-first): any word can match' do
    with_mail do |mail|
      ids = mail.search(query: 'invoice lunch', limit: 10).map(&:id)
      assert_includes ids, '<a@x>'
      assert_includes ids, '<b@x>', 'a message matching only the second word still appears'
    end
  end

  it 'excludes deleted messages' do
    with_mail do |mail|
      assert_empty mail.search(query: 'secret', limit: 10)
    end
  end

  it 'ranks the strongest match first' do
    with_mail do |mail|
      hits = mail.search(query: 'invoice', limit: 1)
      assert_equal '<a@x>', hits.first.id
      assert_equal 'Invoice 2024', hits.first.subject
    end
  end

  it 'applies structured filters' do
    with_mail do |mail|
      assert_equal(['<b@x>'], mail.search(query: 'lunch', limit: 10, from: 'bob').map(&:id))
      # date filter: only the D4 invoice survives after: D2
      assert_equal(['gloda:5'], mail.search(query: 'invoice', limit: 10, after: D2).map(&:id))
      # folder filter narrows to the All-Mail copy
      folders = mail.search(query: 'invoice', limit: 10, folder_uris: ['imap://me@x/[Gmail]/All Mail']).map(&:folder)
      assert_equal ['[Gmail]/All Mail'], folders
    end
  end

  it 'filters by a literal substring in any case, a % or _ included' do
    with_mail do |_, dir|
      db = SQLite3::Database.new(File.join(dir, 'global-messages-db.sqlite'))
      [['100% off', 'a_b@x.example'], ['1000 off', 'axb@x.example'], ['ÁRVÍZ', 'MÄKINEN <m@x.example>']]
        .each_with_index do |(subject, author), i|
          db.execute("INSERT INTO messagesText_content VALUES (?,'',?,'',?,'ŽOFIA <z@x.example>')",
                     [20 + i, subject, author])
          db.execute('INSERT INTO messages VALUES (?,1,1,?,0,NULL)', [20 + i, "n#{i}@x"])
        end
      db.close
      gloda = Gloda.new(gloda_path: File.join(dir, 'global-messages-db.sqlite'), cache_dir: File.join(dir, 'cache2'))
      ids = ->(**filter) { GlodaMail.new(gloda:).search(query: '', limit: 10, **filter).map(&:id).sort }
      assert_equal ['n0@x'], ids[from: 'A_B@']
      assert_equal ['n0@x'], ids[subject: '100%']
      assert_equal ['n2@x'], ids[from: 'mäkinen', subject: 'árvíz']
      assert_equal %w[n0@x n1@x n2@x], ids[to: 'žofia']
    ensure
      gloda&.close
    end
  end

  it "strips Gloda's literal undefined from author and recipients, in search and read" do
    with_mail do |mail|
      hit = mail.search(query: 'lunch', limit: 10, from: 'bob').first
      rec = mail.read('<b@x>')

      [hit, rec].each do |h|
        assert_equal 'Bob <bob@example.com>', h.from
        assert_equal 'me@example.com, Undefined Smith <smith@example.com>', h.to
      end
    end
  end

  it 'reads a full message by Message-ID and by gloda: handle' do
    with_mail do |mail|
      rec = mail.read('<a@x>')
      assert_includes rec.body, 'invoice attached'
      assert_equal 'INBOX', rec.folder
      assert_kind_of Time, rec.date

      assert_includes mail.read('gloda:5').body, 'no header id'
      assert_nil mail.read('<does-not-exist@x>')
    end
  end

  it "lists attachments in Gloda's order, the content type lowercased" do
    with_mail do |mail|
      atts = mail.read('<a@x>').attachments

      assert_equal %w[invoice.pdf logo.png], atts.map(&:name)
      assert_equal 'application/pdf', atts.first.content_type
      assert_equal ['1.2', 84_000, false], [atts.first.part, atts.first.size, atts.first.external]
      assert_empty mail.read('<b@x>').attachments
    end
  end

  it 'tells a message Gloda saw the body of from one indexed from headers alone' do
    with_mail do |mail|
      assert mail.read('<a@x>').downloaded
      assert mail.read('<b@x>').downloaded, 'an empty attachment list is still a seen body'

      rec = mail.read('<f@x>')
      refute rec.downloaded
      assert_equal '', rec.body
      assert_empty rec.attachments
    end
  end

  it 'reads the copy whose body was downloaded, over a headers-only one' do
    with_mail do |mail|
      rec = mail.read('<e@x>')

      assert rec.downloaded
      assert_equal '[Gmail]/All Mail', rec.folder
      assert_equal 'the report is attached', rec.body
      assert_equal 'imap://me@x/[Gmail]/All Mail', rec.folder_uris.first
    end
  end

  it 'counts what the index holds, without the deleted' do
    with_mail do |mail|
      assert_equal ThunderbirdDesktop::Mailbox::Stats.new(messages: 7, downloaded: 5, folders: 2, never_indexed: 0,
                                                          newest: D4),
                   mail.stats
    end
  end

  it 'lists every folder holding a copy, the read row first' do
    with_mail do |mail|
      # The read picks the newest row; both copies share a date, so the order
      # is whichever row came first, and the other folder must follow it.
      uris = mail.read('<a@x>').folder_uris

      assert_equal ['imap://me@x/INBOX', 'imap://me@x/[Gmail]/All Mail'].sort, uris.sort
      assert_equal 2, uris.size
      assert_equal ['imap://me@x/INBOX'], mail.read('gloda:5').folder_uris
    end
  end
  it 'raises for attachment data of an unknown shape, without quoting it' do
    with_mail do |mail, dir|
      ['{"7":[["invoice.pdf"]]}', '{"7":'].each do |json|
        SQLite3::Database.new(File.join(dir, 'global-messages-db.sqlite')) { |db| db.execute('UPDATE messages SET jsonAttributes = ?', [json]) }
        error = assert_raises(ThunderbirdDesktop::UnsupportedSchema) { mail.read('<a@x>') }
        refute_includes error.message, 'invoice'
      end
    end
  end

  # Yields the view over the fixture after +sql+ changed it.
  def with_changed(sql)
    Dir.mktmpdir do |dir|
      path = make_gloda(dir)
      SQLite3::Database.new(path).tap { _1.execute_batch(sql) }.close
      gloda = Gloda.new(gloda_path: path, cache_dir: File.join(dir, 'cache'))
      yield GlodaMail.new(gloda:)
      gloda.close
    end
  end

  it "opens the hit itself when its sender wrote another message's handle as the Message-ID" do
    with_changed("UPDATE messages SET headerMessageID = 'gloda:5' WHERE id = 3") do |mail|
      hit = mail.search(query: 'lunch', limit: 1).first
      assert_equal 'gloda:3', hit.id
      message = mail.read(hit.id)
      assert_equal ['Lunch', 'gloda:3', false], [message.subject, message.id, message.message_id?]
    end
  end

  it 'goes by the newer of two rows a renamed folder has' do
    with_changed(<<~SQL) do |mail|
      INSERT INTO folderLocations VALUES (3,'imap://me@x/Trash',0,'Trash',-1);
      INSERT INTO folderLocations VALUES (4,'imap://me@x/Trash',0,'Trash',20);
      INSERT INTO folderLocations VALUES (5,'imap://me@x/Junk',0,'Junk',-1);
    SQL
      assert_equal ['imap://me@x/Junk'], mail.never_indexed_folder_uris
      assert_equal [4, 1], [mail.stats.folders, mail.stats.never_indexed]
    end
  end
end
