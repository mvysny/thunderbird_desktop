# frozen_string_literal: true

require 'tmpdir'
require 'sqlite3'

describe ThunderbirdDesktop::Contacts do
  US = 1_000_000

  # A fixture exercising the real-data shapes the resolver must survive:
  # a bracketed Name <addr>, a bare address (name trailing, no brackets), a
  # literal "undefined" name, a Sent-folder message (the strong signal), a
  # spoofer who mailed *as* the real contact from a different address, and a
  # two-recipient cell. Folder indexingPriority 60 == Sent.
  def make_gloda(dir)
    path = File.join(dir, 'global-messages-db.sqlite')
    db = SQLite3::Database.new(path)
    db.execute_batch(<<~SQL)
      CREATE TABLE messagesText_content(
        docid INTEGER PRIMARY KEY, c0body, c1subject, c2attachmentNames, c3author, c4recipients);
      CREATE TABLE messages(
        id INTEGER PRIMARY KEY, folderID INTEGER, date INTEGER, headerMessageID TEXT, deleted INTEGER);
      CREATE TABLE folderLocations(
        id INTEGER PRIMARY KEY, folderURI TEXT, dirtyStatus INTEGER, name TEXT, indexingPriority INTEGER);
      CREATE TABLE identities(id INTEGER PRIMARY KEY, contactID INTEGER, kind TEXT, value TEXT);
      INSERT INTO folderLocations VALUES (1,'imap://x/INBOX',0,'INBOX',50);
      INSERT INTO folderLocations VALUES (2,'imap://x/Sent',0,'Sent',60);
      INSERT INTO identities VALUES (1,1,'email','martin@vysny.me');
      INSERT INTO identities VALUES (2,2,'email','alice@acme.com');
    SQL
    text = db.prepare('INSERT INTO messagesText_content VALUES (?,?,?,?,?,?)')
    msg  = db.prepare('INSERT INTO messages VALUES (?,?,?,?,?)')
    add = lambda do |id, folder, author, recipients|
      text.execute(id, 'body', 'subj', '', author, recipients)
      msg.execute(id, folder, 1_600_000_000 * US + id, "<m#{id}@x>", 0)
    end

    # Two received from the real Martin (bracketed + bare forms).
    add.call(1, 1, 'Martin Vysny <martin@vysny.me> Martin Vyšný', 'me@example.com')
    add.call(2, 1, 'martin@vysny.me Martin Vyšný', 'me@example.com')
    # One I *sent* to Martin — the Sent-folder signal (recipient is the contact,
    # author is me and must NOT surface for a "martin" query).
    add.call(3, 2, 'me@example.com', 'Martin Vysny <martin@vysny.me>')
    # A spoofer: mailed *as* "Martin Vysny" from a different address, once.
    add.call(4, 1, 'Martin Vysny <evil@phish.example>', 'me@example.com')
    # Bare address, "undefined" name (no brackets).
    add.call(5, 1, 'support@synergi.so undefined', 'me@example.com')
    # Two recipients in one cell (domain query should return both).
    add.call(6, 2, 'me@example.com', 'Alice <alice@acme.com>, Bob <bob@acme.com>')

    [text, msg].each(&:close)
    db.close
    path
  end

  # Yields the contacts over the fixture; the underlying Gloda is
  # closed on the way out.
  def with_contacts
    Dir.mktmpdir do |dir|
      gloda = ThunderbirdDesktop::Gloda.new(gloda_path: make_gloda(dir), cache_dir: File.join(dir, 'cache'))
      begin
        yield described_class.new(gloda: gloda)
      ensure
        gloda.close
      end
    end
  end

  it 'ranks the real contact above a same-name spoofer, with the Sent signal' do
    with_contacts do |contacts|
      cands = contacts.search(query: 'martin', limit: 10).hits
      addrs = cands.map(&:address)
      assert_equal 'martin@vysny.me', addrs.first, 'the mailed contact ranks first'
      assert_includes addrs, 'evil@phish.example', 'the spoofer still surfaces (honest)'
      assert_operator addrs.index('martin@vysny.me'), :<, addrs.index('evil@phish.example')

      real = cands.find { |c| c.address == 'martin@vysny.me' }
      assert_equal 1, real.sent, 'the Sent message counts as mailed-to'
      assert_equal 'Martin Vysny', real.name, 'the most-seen display name wins'
      spoof = cands.find { |c| c.address == 'evil@phish.example' }
      assert_equal 0, spoof.sent, 'a spoofer is never in Sent'
    end
  end

  it 'never surfaces my own address or a co-recipient for a name query' do
    with_contacts do |contacts|
      addrs = contacts.search(query: 'martin', limit: 10).hits.map(&:address)
      refute_includes addrs, 'me@example.com', 'own address on the Sent message is filtered out'
    end
  end

  it 'extracts a bare address and drops the "undefined" name noise' do
    with_contacts do |contacts|
      cand = contacts.search(query: 'synergi', limit: 10).hits.first
      assert_equal 'support@synergi.so', cand.address
      assert_nil cand.name, 'a literal "undefined" is not a display name'
    end
  end

  it 'returns every matching recipient in a multi-recipient cell (domain query)' do
    with_contacts do |contacts|
      addrs = contacts.search(query: 'acme', limit: 10).hits.map(&:address)
      assert_equal %w[alice@acme.com bob@acme.com], addrs.sort
    end
  end

  it 'reverse-resolves an address to its display name' do
    with_contacts do |contacts|
      cand = contacts.search(query: 'evil@phish.example', limit: 10).hits.first
      assert_equal 'evil@phish.example', cand.address
      assert_equal 'Martin Vysny', cand.name
    end
  end

  it 'tells whether the limit cut something off' do
    with_contacts do |contacts|
      page = contacts.search(query: 'acme', limit: 1)
      assert_equal [1, true], [page.hits.size, page.more?]
      refute_predicate contacts.search(query: 'acme', limit: 2), :more?
      refute_predicate contacts.search(query: '', limit: 2), :more?
    end
  end

  it 'returns nothing for an empty or unmatched query' do
    with_contacts do |contacts|
      assert_empty contacts.search(query: '', limit: 10).hits
      assert_empty contacts.search(query: 'nobodyhere', limit: 10).hits
    end
  end

  it 'counts a domain as known only once the user has sent mail to it (novelty)' do
    with_contacts do |contacts|
      # phish.example and synergi.so only ever wrote to the user: an attacker
      # earns "known" by writing first, so received mail must not count.
      assert_equal %w[vysny.me acme.com],
                   contacts.domains_sent_to(%w[vysny.me acme.com phish.example synergi.so ghost.example])
      # A substring of a Sent recipient's domain is not that domain.
      assert_empty contacts.domains_sent_to(%w[acme.co vysny.me.evil.example])
      assert_empty contacts.domains_sent_to([])
    end
  end

  it 'cannot answer novelty when no Sent-folder mail is indexed' do
    Dir.mktmpdir do |dir|
      path = make_gloda(dir)
      SQLite3::Database.new(path) { |db| db.execute('UPDATE folderLocations SET indexingPriority = 50') }
      gloda = ThunderbirdDesktop::Gloda.new(gloda_path: path, cache_dir: File.join(dir, 'cache'))
      begin
        assert_nil described_class.new(gloda: gloda).domains_sent_to(%w[vysny.me])
      ensure
        gloda.close
      end
    end
  end

  # Yields a resolver over these author cells, oldest first.
  def with_authors(*authors)
    Dir.mktmpdir do |dir|
      path = make_gloda(dir)
      db = SQLite3::Database.new(path)
      db.execute_batch('DELETE FROM messages; DELETE FROM messagesText_content')
      db.transaction do
        authors.each.with_index(1) do |author, id|
          db.execute('INSERT INTO messagesText_content VALUES (?,?,?,?,?,?)', [id, 'b', 's', '', author, 'me@x.org'])
          db.execute('INSERT INTO messages VALUES (?,1,?,?,0)', [id, id * US, "<m#{id}@x>"])
        end
      end
      db.close
      gloda = ThunderbirdDesktop::Gloda.new(gloda_path: path, cache_dir: File.join(dir, 'cache'))
      yield described_class.new(gloda:)
      gloda.close
    end
  end

  it 'finds an address whose .com more messages share than it scans' do
    others = Array.new(described_class::SCAN + 1) { |i| "S#{i} <s#{i}@b#{i}.com>" }
    with_authors(*others, 'Jon Snow <jon@acme.com>') do |contacts|
      assert_equal(['jon@acme.com'], contacts.search(query: 'jon@acme.com', limit: 5).hits.map(&:address))
    end
  end

  it 'keeps a "Last, First" name whole, quoted or not' do
    with_authors('"Koskinen, Mira" <mk@x.example> undefined',
                 'Eve <eve@x.example>, Novák, Bob <bob@x.example>; Ann <ann@x.example>, undisclosed') do |contacts|
      ['koskinen', 'Mira Koskinen'].each do |query|
        found = contacts.search(query:, limit: 5).hits
        assert_equal([['mk@x.example', 'Koskinen, Mira']], found.map { [_1.address, _1.name] })
      end
      assert_equal([['bob@x.example', 'Novák, Bob']],
                   contacts.search(query: 'bob novák', limit: 5).hits.map { [_1.address, _1.name] })
      assert_equal(['Ann'], contacts.search(query: 'ann', limit: 5).hits.map(&:name))
    end
  end

  # @return [Hash{String => Array}] per query, the addresses and names it finds in the cell.
  def found_in(cell, *queries)
    with_authors(cell) do |contacts|
      return queries.to_h { |query| [query, contacts.search(query:, limit: 9).hits.map { [_1.address, _1.name] }] }
    end
  end

  it "never credits a name to the next recipient's address" do
    mira = ['mk@x.example', 'Koskinen, Mira']
    bob = ['bob@x.example', 'Bob']
    assert_equal({ 'mira' => [mira], 'bob' => [bob] },
                 found_in('"Koskinen, Mira" <mk@x.example> Koskinen, Mira, Bob <bob@x.example>', 'mira', 'bob'))
    assert_equal({ 'jane' => [], 'bob' => [bob] }, found_in('Jane Doe, Bob <bob@x.example>', 'jane', 'bob'))
    assert_equal({ 'jane' => [], 'al' => [], 'bob' => [bob] },
                 found_in('Jane, Al, Bob <bob@x.example>', 'jane', 'al', 'bob'))
    assert_equal({ 'jane' => [] }, found_in('Jane, bob@x.example', 'jane'))
    assert_equal({ 'jane' => [] }, found_in('Jane; Bob <bob@x.example>', 'jane'))
  end

  it 'keeps recipients apart whatever quotes their names hold' do
    jane = { 'jane' => [['j@x.example', 'Jane']] }
    assert_equal jane, found_in('Bob 5" <b@x.example>, Jane <j@x.example>, Al 6" <al@x.example>', 'jane')
    assert_equal jane, found_in('"Bob 5\" Lee" <b@x.example>, Jane <j@x.example>, "Al" <al@x.example>', 'jane')
    assert_equal({ 'lee' => [['b@x.example', 'Lee, Bob']] },
                 found_in(%q("Lee, \"Bob\"" <b@x.example>, Jane <j@x.example>), 'lee'))
  end

  it 'splits a cell of stray quotes in no time' do
    cell = "#{'\\"' * 50_000} <b@x.example>"
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    assert_equal ['b@x.example'], found_in(cell, 'b')['b'].map(&:first)
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 5
  end

  it 'takes a query in any encoding' do
    with_authors('Lea Mäkinen <lea@x.example>') do |contacts|
      ['lea'.b, 'Mäkinen'.b, 'Mäkinen'.encode('ISO-8859-1'), 'Mäkinen'.encode('UTF-16LE'), "lea\xFF"].each do |query|
        assert_equal ['lea@x.example'], contacts.search(query:, limit: 5).hits.map(&:address), query.inspect
      end
    end
  end

  it 'matches a name with or without its accents' do
    with_authors('Lea Mäkinen <lea@x.example>', 'Jose Garcia <jose@x.example>') do |contacts|
      %W[makinen MÄKINEN Ma\u0308kinen].each do |query|
        assert_equal(['lea@x.example'], contacts.search(query:, limit: 5).hits.map(&:address), query)
      end
      assert_equal(['jose@x.example'], contacts.search(query: 'José García', limit: 5).hits.map(&:address))
    end
  end
end
