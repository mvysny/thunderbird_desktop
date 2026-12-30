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

  INBOX = 'imap://me%40example.com@imap.example.com/INBOX'
  ALL_MAIL = 'imap://me%40example.com@imap.example.com/[Gmail]/All Mail'

  # Changes the index in a way that FakeProfile can't.
  def sql(fake, statement, *binds)
    SQLite3::Database.new(fake.profile.gloda_path) { |db| db.execute(statement, binds) }
  end

  # Yields a Gloda::Mail over an index with a Gmail-style duplicate (same
  # Message-ID in INBOX + All Mail), a deleted row and a header-less one, and
  # the FakeProfile it is in. The mails' row ids are 1 to 8, in this order.
  def with_mail
    Dir.mktmpdir do |dir|
      fake = ThunderbirdDesktop::Testing::FakeProfile.new(File.join(dir, 'profile'))
      all_mail = '[Gmail]/All Mail'
      ['Inbox', all_mail].each do |folder|
        fake.mail(id: 'a@x', from: 'Alice <alice@example.com>', subject: 'Invoice 2024', date: D1, folder:,
                  body: 'Please find the invoice attached', attachments: { 'invoice.pdf' => '%PDF' })
      end
      fake.mail(id: 'b@x', from: 'Bob <bob@example.com>', subject: 'Lunch', body: 'lunch plans tomorrow', date: D2,
                to: ['me@example.com', 'Undefined Smith <smith@example.com>'])
      fake.mail(id: 'c@x', from: 'carol@example.com', subject: 'Old', body: 'secret invoice deleted stuff', date: D3)
      sql(fake, "UPDATE messages SET deleted = 1 WHERE headerMessageID = 'c@x'")
      fake.mail(id: 'none', from: 'dave@example.com', subject: 'NoID', date: D4,
                body: 'another invoice with no header id')
      sql(fake, "UPDATE messages SET headerMessageID = '' WHERE headerMessageID = 'none'")
      erin = { id: 'e@x', from: 'erin@example.com', subject: 'Quarterly report', date: D1 }
      fake.mail(**erin, downloaded: false)
      fake.mail(**erin, folder: all_mail, body: 'the report is attached', attachments: { 'report.pdf' => '%PDF' })
      fake.mail(id: 'f@x', from: 'frank@example.com', subject: 'Photos', date: D1, downloaded: false)

      gloda = Gloda.new(gloda_path: fake.profile.gloda_path, cache_dir: File.join(dir, 'cache'))
      yield GlodaMail.new(gloda:), fake
    ensure
      gloda&.close
    end
  end

  it 'dedups Gmail label duplicates by Message-ID' do
    with_mail do |mail|
      hits = mail.search(query: 'invoice', limit: 10)
      ids = hits.map(&:id)
      assert_equal 1, ids.count('a@x'), 'the All-Mail duplicate is collapsed'
      assert_includes ids, 'gloda:5', 'header-less message gets a gloda: handle'
    end
  end

  it 'shows a deduped hit from the copy whose body was downloaded' do
    with_mail do |mail|
      # Both e@x copies match on the subject; the headers-only one, a
      # shorter document, outranks the other.
      hits = mail.search(query: 'quarterly', limit: 10)

      assert_equal(['e@x'], hits.map(&:id))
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
      assert_includes ids, 'a@x'
      assert_includes ids, 'b@x', 'a message matching only the second word still appears'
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
      assert_equal 'a@x', hits.first.id
      assert_equal 'Invoice 2024', hits.first.subject
    end
  end

  it 'applies structured filters' do
    with_mail do |mail|
      assert_equal(['b@x'], mail.search(query: 'lunch', limit: 10, from: 'bob').map(&:id))
      # date filter: only the D4 invoice survives after: D2
      assert_equal(['gloda:5'], mail.search(query: 'invoice', limit: 10, after: D2).map(&:id))
      # folder filter narrows to the All-Mail copy
      folders = mail.search(query: 'invoice', limit: 10, folder_uris: [ALL_MAIL]).map(&:folder)
      assert_equal ['[Gmail]/All Mail'], folders
    end
  end

  it 'filters by a literal substring in any case, a % or _ included' do
    with_mail do |mail, fake|
      [['100% off', 'a_b@x.example'], ['1000 off', 'axb@x.example'], ['ÁRVÍZ', 'MÄKINEN <m@x.example>']]
        .each_with_index { |(subject, from), i| fake.mail(id: "n#{i}@x", subject:, from:, to: ['ŽOFIA <z@x.example>']) }
      ids = ->(**filter) { mail.search(query: '', limit: 10, **filter).map(&:id).sort }
      assert_equal ['n0@x'], ids[from: 'A_B@']
      assert_equal ['n0@x'], ids[subject: '100%']
      assert_equal ['n2@x'], ids[from: 'mäkinen', subject: 'árvíz']
      assert_equal %w[n0@x n1@x n2@x], ids[to: 'žofia']
    end
  end

  it 'filters by a recipient in a Cc, by name or address, but not by the author' do
    with_mail do |mail, fake|
      fake.mail(id: 'cc@x', from: 'Gina <gina@example.com>', to: ['me@example.com'], cc: ['Žofia <zofia@lumo.example>'],
                subject: 'Kiln', body: 'the kiln is hot')
      ['žofia', 'ZOFIA@lumo', 'Žofia <zofia@'].each do |to|
        assert_equal ['cc@x'], mail.search(query: '', limit: 9, to:).map(&:id), to
        assert_equal ['cc@x'], mail.search(query: 'kiln', limit: 9, to:).map(&:id), to
      end
      assert_empty mail.search(query: '', limit: 9, to: 'gina')
      assert_empty mail.search(query: '', limit: 9, to: 'zofia%')
    end
  end

  it "strips Gloda's literal undefined from author and recipients, in search and read" do
    with_mail do |mail|
      hit = mail.search(query: 'lunch', limit: 10, from: 'bob').first
      rec = mail.read('b@x')

      [hit, rec].each do |h|
        assert_equal 'Bob <bob@example.com>', h.from
        assert_equal 'me@example.com, Undefined Smith <smith@example.com>', h.to
      end
    end
  end

  it 'loses no recipient of an odd header, in search and read' do
    { 'Ann <ann @ x.example> undefined' => ['Ann <ann @ x.example>', 'ann@x.example'],
      # With a card that Gloda knows, and ones that it doesn't, after which a part of the header can be lost:
      'Ann <ann @ x.example> Ann Lee' => ['Ann <ann @ x.example>', 'Ann Lee <ann@x.example>'],
      'bob@x.example, Ann <ann @ x.example> undefined Ann Lee' =>
        ['bob@x.example, Ann <ann @ x.example> undefined Ann Lee', 'bob@x.example', 'ann@x.example'],
      'ann@x.example, Team: ; undefined' => ['ann@x.example, Team: ;', 'ann@x.example'],
      '<> undefined' => ['<>', 'null'],
      'ann@x.example, bob@x.example, Ann <ann@x.example> Ann Lee undefined' =>
        ['ann@x.example, bob@x.example,', 'ann@x.example', 'bob@x.example'],
      "'ann@x.example' <ann@x.example> Ann Lee" => ["'ann@x.example' <ann@x.example>", 'ann@x.example'],
      %("'ann@x.example'" <ann@x.example> Ann Lee) => [%("'ann@x.example'" <ann@x.example>), 'ann@x.example'],
      "'ann@x.example' <ann@old.example> Ann Lee" => ["'ann@x.example'", 'ann@x.example'], # the card's is another
      "'ann@x.example' <ann@x.example>, bob@x.example Ann Lee undefined" =>
        ["'ann@x.example' <ann@x.example>, bob@x.example", 'ann@x.example', 'bob@x.example'],
      'ann@x.example (Ann (work) Lee) Lee, Ann' => ['ann@x.example', 'ann@x.example'] }
      .each do |text, (shown, *to)|
        with_mail do |mail, fake|
          fake.mail(id: 'odd@x', from: 'Bob <bob@example.com>', to:, subject: 'Odd')
          sql(fake, "UPDATE messagesText_content SET c4recipients = ? WHERE c1subject = 'Odd'", text)
          assert_equal [shown] * 2, [mail.search(query: 'odd', limit: 1).first.to, mail.read('odd@x').to]
        end
      end
  end

  it 'looks for a recipient in a mail to thousands in no time' do
    with_mail do |mail, fake|
      to, cc = %w[a b].map { |name| Array.new(5000) { "#{name}#{_1}@evil.example" } }
      fake.mail(id: 'many@x', from: 'eve@evil.example', to:, cc:, subject: 'Many')
      mail.search(query: '', limit: 1) # copies the index
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      assert_equal %w[many@x], mail.search(query: '', limit: 9, to: 'evil').map(&:id)
      assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 2
    end
  end

  it 'shows and finds a mail whose people the index lacks' do
    [nil, '{"43":'].each do |json|
      with_mail do |mail, fake|
        fake.mail(id: 'odd@x', from: 'Bob <bob@example.com>', to: ['ann@x.example'], subject: 'Odd')
        sql(fake, "UPDATE messages SET jsonAttributes = ? WHERE headerMessageID = 'odd@x'", json)
        [{ query: 'odd' }, { query: '', to: 'ann' }].each do |search|
          assert_equal(['ann@x.example'], mail.search(**search, limit: 1).map(&:to))
        end
      end
    end
  end

  it 'shows no address-book name after the recipients, in search and read' do
    with_mail do |mail, fake|
      fake.mail(id: 'people@x', from: 'Bob <bob@example.com>', to: ['Mira <mira@lumo.example>', 'tomas@garden.example'],
                subject: 'People')
      sql(fake, "UPDATE messagesText_content SET c4recipients = ? WHERE c1subject = 'People'",
          'Mira <mira@lumo.example>, tomas@garden.example Mira Koskinen undefined')
      [mail.search(query: 'people', limit: 1).first, mail.read('people@x')].each do |found|
        assert_equal 'Mira <mira@lumo.example>, tomas@garden.example', found.to
      end
    end
  end

  it 'reads a full message by Message-ID and by gloda: handle' do
    with_mail do |mail|
      rec = mail.read('a@x')
      assert_includes rec.body, 'invoice attached'
      assert_equal 'INBOX', rec.folder
      assert_kind_of Time, rec.date

      assert_includes mail.read('gloda:5').body, 'no header id'
      assert_nil mail.read('does-not-exist@x')
    end
  end

  it "lists attachments in Gloda's order, the content type lowercased" do
    with_mail do |mail, fake|
      # The attribute's id is per profile, so not the 51 seen live.
      sql(fake, "UPDATE attributeDefinitions SET id = 7 WHERE name = 'attachmentInfos'")
      sql(fake, "INSERT INTO attributeDefinitions VALUES (6, 'built-in', 'attachmentTypes')")
      sql(fake, 'UPDATE messages SET jsonAttributes = ? WHERE id = 1',
          JSON.generate('6' => ['application/pdf'],
                        '7' => [['invoice.pdf', 'Application/PDF', 84_000, '1.2', nil, false],
                                ['logo.png', 'image/png', -1, '1.1.2', nil, false]]))
      atts = mail.read('a@x').attachments

      assert_equal %w[invoice.pdf logo.png], atts.map(&:name)
      assert_equal 'application/pdf', atts.first.content_type
      assert_equal ['1.2', 84_000, false], [atts.first.part, atts.first.size, atts.first.external]
      assert_empty mail.read('b@x').attachments
    end
  end

  it 'tells a message Gloda saw the body of from one indexed from headers alone' do
    with_mail do |mail, fake|
      assert mail.read('a@x').downloaded
      assert mail.read('b@x').downloaded, 'an empty attachment list is still a seen body'
      assert mail.read(fake.mail(from: 'bob@example.com', subject: 'Hi', body: '')).downloaded, 'and so is an empty one'

      rec = mail.read('f@x')
      refute rec.downloaded
      assert_equal '', rec.body
      assert_empty rec.attachments
    end
  end

  it 'reads the copy whose body was downloaded, over a headers-only one' do
    with_mail do |mail|
      rec = mail.read('e@x')

      assert rec.downloaded
      assert_equal '[Gmail]/All Mail', rec.folder
      assert_equal 'the report is attached', rec.body
      assert_equal ALL_MAIL, rec.folder_uris.first
    end
  end

  it 'counts what the index holds, without the deleted' do
    with_mail do |mail|
      assert_equal ThunderbirdDesktop::Mailbox::Stats.new(messages: 7, downloaded: 5, folders: 4, never_indexed: 1,
                                                          newest: D4),
                   mail.stats
    end
  end

  it 'lists every folder holding a copy, the read row first' do
    with_mail do |mail|
      # The read picks the newest row; both copies share a date, so the order
      # is whichever row came first, and the other folder must follow it.
      uris = mail.read('a@x').folder_uris

      assert_equal [INBOX, ALL_MAIL].sort, uris.sort
      assert_equal 2, uris.size
      assert_equal [INBOX], mail.read('gloda:5').folder_uris
    end
  end

  it 'raises for attachment data of an unknown shape, without quoting it' do
    with_mail do |mail, fake|
      ['{"51":[["invoice.pdf"]]}', '{"51":'].each do |json|
        sql(fake, 'UPDATE messages SET jsonAttributes = ?', json)
        error = assert_raises(ThunderbirdDesktop::UnsupportedSchema) { mail.read('a@x') }
        refute_includes error.message, 'invoice'
      end
    end
  end

  it "opens the hit itself when its sender wrote another message's handle as the Message-ID" do
    with_mail do |mail, fake|
      sql(fake, "UPDATE messages SET headerMessageID = 'gloda:5' WHERE id = 3")
      hit = mail.search(query: 'lunch', limit: 1).first
      assert_equal 'gloda:3', hit.id
      message = mail.read(hit.id)
      assert_equal ['Lunch', 'gloda:3', false], [message.subject, message.id, message.message_id?]
    end
  end

  it 'goes by the newer of two rows a renamed folder has' do
    with_mail do |mail, fake|
      # Trash is out of the index in its first row, and in it in this one.
      sql(fake, 'INSERT INTO folderLocations(folderURI, name, indexingPriority) SELECT folderURI, name, 20 ' \
                "FROM folderLocations WHERE name = 'Trash'")
      junk = INBOX.sub('INBOX', 'Junk')
      sql(fake, "INSERT INTO folderLocations(folderURI, name, indexingPriority) VALUES (?, 'Junk', -1)", junk)
      assert_equal [junk], mail.never_indexed_folder_uris
      assert_equal [5, 1], [mail.stats.folders, mail.stats.never_indexed]
    end
  end
end
