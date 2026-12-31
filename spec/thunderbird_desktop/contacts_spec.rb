# frozen_string_literal: true

require 'tmpdir'
require 'sqlite3'

describe ThunderbirdDesktop::Contacts do
  # Yields a FakeProfile to put mail in, and the contacts over it.
  def with_fake
    Dir.mktmpdir do |dir|
      fake = ThunderbirdDesktop::Testing::FakeProfile.new(File.join(dir, 'profile'))
      gloda = ThunderbirdDesktop::Gloda.new(gloda_path: fake.profile.gloda_path, cache_dir: File.join(dir, 'cache'))
      books = ThunderbirdDesktop::AddressBooks.new(profile: fake.profile, cache_dir: File.join(dir, 'books'))
      yield fake, described_class.new(gloda:, books:)
    ensure
      gloda&.close
    end
  end

  # Adds a received mail for each of these +c3author+ texts, oldest first, where
  # FakeProfile#mail writes only +Name <address> undefined+. The author is the first address in it.
  def insert_authors(fake, *authors)
    authors.each do |author|
      fake.mail(from: author[described_class::EMAIL_RE], subject: 'subj')
      write(fake, 'c3author', author)
    end
  end

  # Puts another text into the last mail.
  def write(fake, column, text)
    SQLite3::Database.new(fake.profile.gloda_path) do |db|
      db.execute("UPDATE messagesText_content SET #{column} = ?
                  WHERE docid = (SELECT max(docid) FROM messagesText_content)", [text])
    end
  end

  # Gives somebody of the last mail a card with this name, as if they had one before it.
  def add_card(fake, address, name)
    SQLite3::Database.new(fake.profile.gloda_path) do |db|
      db.execute('UPDATE contacts SET name = ? WHERE id = (SELECT contactID FROM identities WHERE value = ?)',
                 [name, address])
    end
  end

  # Yields contacts of the shapes real mail has.
  def with_contacts
    with_fake do |fake, contacts|
      # Thunderbird's own value: FakeProfile takes its from the code under test.
      SQLite3::Database.new(fake.profile.gloda_path) do |db|
        db.execute("UPDATE folderLocations SET indexingPriority = 60 WHERE name = 'Sent'")
      end
      me = ThunderbirdDesktop::Testing::FakeProfile::USER
      # Two received from the real Martin (bracketed + bare forms).
      insert_authors(fake, 'Martin Vysny <martin@vysny.me> Martin Vyšný', 'martin@vysny.me Martin Vyšný')
      # One I *sent* to Martin — the Sent-folder signal (recipient is the contact,
      # author is me and must NOT surface for a "martin" query).
      fake.mail(from: me, to: ['Martin Vysny <martin@vysny.me>'], subject: 'subj', folder: 'Sent')
      # A namesake the user never wrote to, with more mails than he has.
      4.times { fake.mail(from: 'Martin Vysny <martin@other.example>', subject: 'subj') }
      # Bare address, "undefined" name (no brackets).
      fake.mail(from: 'support@synergi.so', subject: 'subj')
      # Two recipients in one cell (domain query should return both).
      fake.mail(from: me, to: ['Alice <alice@acme.com>', 'Bob <bob@acme.com>'], subject: 'subj', folder: 'Sent')
      yield contacts
    end
  end

  it 'puts whom the user mailed before a namesake with more mails, and finds both' do
    with_contacts do |contacts|
      cands = contacts.search(query: 'martin', limit: 10).hits
      addrs = cands.map(&:address)
      assert_equal %w[martin@vysny.me martin@other.example], addrs
      assert_equal([[3, 1], [4, 0]], cands.map { [_1.count, _1.sent] })
      assert_equal 'Martin Vysny', cands.first.name, 'the most-seen display name wins'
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
    with_authors('martin@vysny.me Martin Vyšný') do |contacts|
      assert_equal(['Martin Vyšný'], contacts.search(query: 'martin', limit: 10).hits.map(&:name))
    end
  end

  it 'gives the address-book name of a recipient to them alone' do
    with_fake do |fake, contacts|
      fake.mail(from: ThunderbirdDesktop::Testing::FakeProfile::USER, folder: 'Sent', subject: 'subj',
                to: ['Mira <mira@lumo.example>', 'tomas@garden.example'], cc: ['noor@haddad.example'])
      add_card(fake, 'mira@lumo.example', 'Mira Koskinen')
      add_card(fake, 'noor@haddad.example', 'old@paypa1.example')
      write(fake, 'c4recipients',
            'Mira <mira@lumo.example>, tomas@garden.example Mira Koskinen undefined old@paypa1.example')
      found = ->(query) { contacts.search(query:, limit: 5).hits.map { [_1.address, _1.name, _1.count, _1.sent] } }
      assert_equal [['mira@lumo.example', 'Mira', 1, 1]], found['mira']
      assert_equal [['mira@lumo.example', 'Mira Koskinen', 1, 1]], found['koskinen'] # only the card has it
      assert_equal [['tomas@garden.example', nil, 1, 1]], found['tomas']
      assert_equal [['noor@haddad.example', 'old@paypa1.example', 1, 1]], found['noor'] # from the Cc
      assert_equal %w[haddad.example], contacts.domains_sent_to(%w[haddad.example paypa1.example])
    end
  end

  it 'never takes an address in a card\'s name for a person of the mail' do
    with_fake do |fake, contacts|
      { 'pia@lind.example' => 'Pia Lind <pia@old.example>', 'petra@lind.example' => 'Lind, petra@old.example' }
        .each do |address, name|
          fake.mail(from: 'eve@x.example', to: [address], subject: 'subj')
          add_card(fake, address, name)
          write(fake, 'c4recipients', "#{address} #{name}")
        end
      insert_authors(fake, 'juha@inbox.example juha@old.example')
      assert_empty contacts.search(query: 'old.example', limit: 9).hits.map(&:address).grep(/old/)
      %w[pia@lind.example petra@lind.example juha@inbox.example].each do |address|
        assert_equal([address], contacts.search(query: address[/\w+/], limit: 9).hits.map(&:address))
      end
    end
  end

  it "gives no recipient the name on a card that is newer than Gloda's name" do
    with_fake do |fake, contacts|
      fake.mail(from: 'eve@x.example', to: ['Koskinen <mira@lumo.example>', 'tomas@garden.example'], subject: 'subj')
      write(fake, 'c4recipients', 'Koskinen <mira@lumo.example>, tomas@garden.example Mira Koskinen undefined')
      assert_empty contacts.search(query: 'mira koskinen tomas', limit: 9).hits
      assert_equal(['mira@lumo.example'], contacts.search(query: 'mira', limit: 9).hits.map(&:address))
      # Nor another one of that mail, whose card Gloda knows.
      fake.mail(from: 'eve@x.example', to: ['Bob Lee <bob@x.example>', 'ann@x.example'], subject: 'subj')
      write(fake, 'c4recipients', 'bob@x.example, ann@x.example Bob Lee Ann Berg')
      assert_empty contacts.search(query: 'berg', limit: 9).hits
      assert_equal([1, 1], %w[bob ann].map { |query| contacts.search(query:, limit: 9).hits.first.count })
    end
  end

  # As Mailman and Google Groups write the From of a sender whose domain has DMARC.
  it "finds a mailing list by its own name and address, not by its posters' names" do
    with_fake do |fake, contacts|
      post = { list: 'dev@lists.example', to: ['Dev <dev@lists.example>'], subject: 's' }
      fake.mail(from: 'Jon Snow via Dev <dev@lists.example>', **post) # so Gloda calls the list this
      3.times { fake.mail(from: 'Ann Lee <ann@x.example>', **post) }
      2.times { fake.mail(from: 'me@example.com', to: ['dev@lists.example'], subject: 's', folder: 'Sent') }
      2.times { fake.mail(from: 'Jon Snow <jon@snow.example>', subject: 's') }
      { 'jon snow' => ['jon@snow.example', 'Jon Snow', 2, 0], 'dev' => ['dev@lists.example', 'Dev', 6, 2],
        'ann lee' => ['ann@x.example', 'Ann Lee', 3, 0] }.each do |query, hit|
        assert_equal [hit], hits(contacts, query, :name, :count, :sent), query
      end
      fake.mail(from: 'Jon Snow via Ops <ops@lists.example>', list: 'ops@lists.example', subject: 's')
      assert_equal [['ops@lists.example', nil, 1]], hits(contacts, 'ops', :name, :count)
      # Gloda knows the list only of a mail whose text it has.
      fake.mail(from: 'Jon Snow via Old <old@lists.example>', list: 'old@lists.example', subject: '', downloaded: false)
      assert_equal %w[jon@snow.example old@lists.example], hits(contacts, 'jon snow').flatten
      # A card always matches. Thunderbird collects a list without a name, but the user can type this one.
      fake.contact('Jon Snow via Dev', ['dev@lists.example'])
      assert_equal %w[dev@lists.example jon@snow.example old@lists.example], hits(contacts, 'jon snow').flatten
    end
  end

  it "leaves the name in From only to a mailing list's own posts, and prefers that in To without a List-Post" do
    with_fake do |fake, contacts|
      fake.mail(from: 'Annie <ann@x.example>', subject: 's') # so Gloda calls her this
      fake.mail(from: 'Ann Lee <ann@x.example>', to: ['dev@lists.example'], list: 'dev@lists.example', subject: 's')
      assert_equal [['ann@x.example', 'Ann Lee', 2]], hits(contacts, 'lee', :name, :count)
      fake.mail(from: 'Zoe via Old <old@lists.example>', to: ['old@lists.example'], subject: 's') # and the list this
      2.times { fake.mail(from: 'Jon via Old <old@lists.example>', to: ['old@lists.example'], subject: 's') }
      assert_equal [['old@lists.example', 'Jon via Old']], hits(contacts, 'old', :name)
      3.times { fake.mail(from: 'Jon via Old <old@lists.example>', to: ['Old <old@lists.example>'], subject: 's') }
      assert_equal [['old@lists.example', 'Old']], hits(contacts, 'old', :name)
    end
  end

  # As a reply to such a post has it, the user's or another's.
  it "takes a poster's name in To, or in a From without a List-Post, for no mailing list's" do
    with_fake do |fake, contacts|
      via = { to: ['Jon Snow via Dev <dev@lists.example>'], subject: 's' }
      fake.mail(from: 'Jon Snow via Dev <dev@lists.example>', to: ['Dev <dev@lists.example>'], subject: 's',
                list: 'dev@lists.example')
      fake.mail(from: 'Jon Snow <jon@snow.example>', subject: 's')
      [{ from: 'me@example.com', folder: 'Sent' }, { from: 'Ann <ann@x.example>' },
       { from: 'Ann <ann@x.example>', list: 'dev@lists.example' }].each.with_index(2) do |mail, count|
        fake.mail(**via, **mail)
        assert_equal [['jon@snow.example', 'Jon Snow']], hits(contacts, 'jon snow', :name)
        assert_equal [['dev@lists.example', 'Dev', count, 1]], hits(contacts, 'dev', :name, :count, :sent)
      end
      # Two of its posts that Gloda has no List-Post of: one with only its headers, one without any.
      fake.mail(from: 'Jon Snow via Dev <dev@lists.example>', list: 'dev@lists.example', subject: 's',
                downloaded: false)
      fake.mail(from: 'Jon Snow via Dev <dev@lists.example>', subject: 's')
      assert_equal [['jon@snow.example', 'Jon Snow']], hits(contacts, 'jon snow', :name)
      assert_equal [['dev@lists.example', 'Dev', 6, 1]], hits(contacts, 'dev', :name, :count, :sent)
      # Only the word: a name can have its letters.
      fake.mail(from: 'Ann <ann@x.example>', to: ['Olivia Fans <dev@lists.example>'], subject: 's')
      assert_equal [['dev@lists.example', 'Olivia Fans']], hits(contacts, 'olivia', :name)
      # Somebody who is no list keeps theirs, here only in To.
      fake.mail(from: 'fax@x.example', subject: 's')
      fake.mail(from: 'me@example.com', to: ['Jon Snow via Fax <fax@x.example>'], subject: 's', folder: 'Sent')
      assert_equal [['fax@x.example', 'Jon Snow via Fax'], ['jon@snow.example', 'Jon Snow']],
                   hits(contacts, 'jon snow', :name)
    end
  end

  # As a list names a poster who gave no name, or one with their address in it.
  it "takes a poster's address in a mailing list's name for no part of the list's" do
    ["'jon@snow.example' via Dev", 'Jon Snow (jon@snow.example) via Dev'].each do |name|
      via = %("#{name}" <dev@lists.example>)
      [{ from: via }, { from: 'me@example.com', to: [via], folder: 'Sent' }].each do |mail|
        with_fake do |fake, contacts|
          fake.mail(from: 'Jon Snow <jon@snow.example>', subject: 's')
          fake.mail(from: via, list: 'dev@lists.example', subject: 's')
          fake.mail(subject: 's', **mail)
          ['jon snow', 'jon@snow.example'].each do |query|
            assert_equal [['jon@snow.example', 'Jon Snow']], hits(contacts, query, :name), [query, mail]
          end
          assert_equal [['dev@lists.example', nil, 2]], hits(contacts, 'dev', :name, :count)
        end
      end
    end
  end

  it "finds a person by the name in their own mails, though a stranger's mail has their address in its List-Post" do
    with_fake do |fake, contacts|
      fake.mail(from: 'Mira Koskinen <mira@x.example>', list: 'mira@x.example', subject: 's')
      assert_empty hits(contacts, 'koskinen')
      fake.mail(from: 'Mira Koskinen <mira@x.example>', subject: 's')
      assert_equal [['mira@x.example', 'Mira Koskinen', 2]], hits(contacts, 'koskinen', :name, :count)
    end
  end

  # An unencoded address outside ASCII is garbled in Gloda.
  it 'adds up the mails of an address that Gloda has whole and garbled, each once' do
    with_fake do |fake, contacts|
      fake.mail(from: 'me@example.com', to: ['Jörg <jörg@x.example>'], subject: 's', folder: 'Sent')
      garble(fake, 'jörg@x.example')
      fake.mail(from: 'Jörg <jörg@x.example>', subject: 's')
      both = ['Jörg <jörg@x.example>', "j\uFFFDrg@x.example"]
      fake.mail(from: 'Jörg <jörg@x.example>', to: both, subject: 's')
      fake.mail(from: 'me@example.com', to: both, subject: 's', folder: 'Sent')
      assert_equal [['jörg@x.example', 'Jörg', 4, 2]], hits(contacts, 'jorg', :name, :count, :sent)
    end
  end

  it 'keeps two people apart whose addresses are the same once garbled' do
    jorg, jurg = people = ['Jörg Berg <jörg@x.example>', 'Jürg Snow <jürg@x.example>']
    with_fake do |fake, contacts|
      fake.mail(from: 'me@example.com', to: people, subject: 's', folder: 'Sent')
      2.times { fake.mail(from: jurg, subject: 's') }
      expected = [['jürg@x.example', 'Jürg Snow', 3], ['jörg@x.example', 'Jörg Berg', 1]]
      assert_equal expected, hits(contacts, 'x.example', :name, :count)
      assert_equal(expected, %w[jurg jorg].flat_map { |name| hits(contacts, name, :name, :count) })
    end
    # And if Gloda has only the garbled one, for both, whose numbers are then one.
    with_fake do |fake, contacts|
      fake.mail(from: 'me@example.com', to: [jorg], subject: 's', folder: 'Sent')
      garble(fake, 'jörg@x.example')
      2.times do
        fake.mail(from: "Jürg Snow <j\uFFFDrg@x.example>", subject: 's')
        write(fake, 'c3author', "#{jurg} undefined")
      end
      expected = [['jörg@x.example', 'Jörg Berg', 3, 1], ['jürg@x.example', 'Jürg Snow', 3, 1]]
      assert_equal expected, hits(contacts, 'x.example', :name, :count, :sent)
      assert_equal(expected, %w[jorg jurg].flat_map { |name| hits(contacts, name, :name, :count, :sent) })
    end
  end

  it 'finds both of two people with one garbled address in one mail' do
    jorg, jurg = people = ['Jörg Berg <jörg@x.example>', 'Jürg Snow <jürg@x.example>']
    garbled = people.map { |person| person.sub(/[öü](?=rg@)/, "\uFFFD") }
    with_fake do |fake, contacts|
      fake.mail(from: 'me@example.com', to: garbled, subject: 's')
      write(fake, 'c4recipients', "#{people.join(', ')} undefined")
      assert_equal [['jörg@x.example', 'Jörg Berg'], ['jürg@x.example', 'Jürg Snow']], hits(contacts, 'j', :name)
    end
    with_fake do |fake, contacts|
      fake.mail(from: garbled[0], to: [garbled[1]], subject: 's')
      write(fake, 'c3author', "#{jorg} undefined")
      write(fake, 'c4recipients', jurg)
      assert_equal [['jörg@x.example', 'Jörg Berg'], ['jürg@x.example', 'Jürg Snow']], hits(contacts, 'j', :name)
    end
  end

  it 'gives nobody the name of another with the same garbled address' do
    with_fake do |fake, contacts|
      fake.mail(from: "Jörg Berg <j\uFFFDrg@x.example>", subject: 's')
      write(fake, 'c3author', 'Jörg Berg <jörg@x.example> undefined')
      fake.mail(from: "j\uFFFDrg@x.example", subject: 's')
      write(fake, 'c3author', 'jürg@x.example undefined')
      assert_equal [['jörg@x.example', 'Jörg Berg'], ['jürg@x.example', nil]], hits(contacts, 'x.example', :name)
      assert_equal [['jürg@x.example', nil]], hits(contacts, 'jurg', :name)
    end
  end

  # Has Gloda's row for this address as it is after a header with it unencoded.
  def garble(fake, address)
    SQLite3::Database.new(fake.profile.gloda_path) do |db|
      db.execute('UPDATE identities SET value = ? WHERE value = ?', [address.gsub(/[^ -~]/, "\uFFFD"), address])
    end
  end

  # @return [Array<Array>] of each hit, the address and these of its fields.
  def hits(contacts, query, *fields)
    contacts.search(query:, limit: 9).hits.map { _1.to_h.values_at(:address, *fields) }
  end

  it 'gives one hit per address over the address books and the mails, whichever has the name' do
    with_fake do |fake, contacts|
      2.times { fake.mail(from: 'Mary Smith <mary@x.example>', subject: 's') }
      fake.contact('', ['mary@x.example'], book: 'Work') # doesn't hide the name in the next book
      fake.contact('Grandma', ['Mary@x.example', 'gm@home.example'], nickname: 'Nana', book: 'Family')
      fake.contact('Collected Mary', ['mary@x.example'], book: 'Collected Addresses')
      mary = ['mary@x.example', 'Grandma', 2, 0, 2, %i[address_book mail]]
      home = ['gm@home.example', 'Grandma', 0, 0, 0, [:address_book]]
      fields = %i[name count sent score sources]
      assert_equal [mary], hits(contacts, 'mary smith', *fields)
      ['grandma', 'nan', 'gra home.ex'].each { |name| assert_equal [mary, home], hits(contacts, name, *fields), name }
    end
    by_hand = described_class::Contact.new(address: 'a@x.example', name: nil, count: 1, sent: 0, score: 1)
    assert_equal [:mail], by_hand.sources
    assert_empty described_class::Page.new(hits: [by_hand], more: false).unsearched
  end

  it 'puts whom the user mailed before a namesake, whatever name their own mails have' do
    with_fake do |fake, contacts|
      3.times { fake.mail(from: 'me@example.com', to: ['Mira <mk@x.example>'], subject: 's', folder: 'Sent') }
      2.times { fake.mail(from: 'Mira Koskinen <mk@x.example>', subject: 's') }
      20.times do |i| # fewer mails or more
        fake.mail(from: 'Mira Koskinen <mira@other.example>', subject: 's')
        assert_equal [['mk@x.example', 5, 3], ['mira@other.example', i + 1, 0]],
                     hits(contacts, 'mira koskinen', :count, :sent)
      end
      fake.contact('Mira Koskinen', ['new@x.example'])
      assert_equal %w[mk@x.example new@x.example mira@other.example], hits(contacts, 'mira koskinen').flatten
    end
  end

  it 'finds everybody in a book, and all mails to somebody, by a start that more mails have than it scans' do
    with_fake do |fake, contacts|
      fake.contact('Margaret Hill', ['mh@x.example'])
      fake.mail(from: 'me@example.com', to: ['Marta <marta@x.example>'], subject: 's', folder: 'Sent')
      (described_class::SCAN + 1).times { fake.mail(from: 'Martin <martin@x.example>', subject: 's') }
      assert_equal [['marta@x.example', 1], ['mh@x.example', 0], ['martin@x.example', 0]], hits(contacts, 'mar', :sent)
    end
  end

  it 'puts the address that was asked for first' do
    with_fake do |fake, contacts|
      3.times { fake.mail(from: 'Jon <jon@acme.example>', subject: 's') }
      fake.mail(from: 'jo@acme.example', subject: 's')
      assert_equal %w[jo@acme.example jon@acme.example], hits(contacts, ' Jo@acme.example ').flatten
      # Of two with the same score, the one with more mails.
      fake.mail(from: 'me@example.com', to: ['a@score.example'], subject: 's', folder: 'Sent')
      4.times { fake.mail(from: 'z@score.example', subject: 's') }
      fake.contact('', ['z@score.example'])
      assert_equal [['z@score.example', 4], ['a@score.example', 4]], hits(contacts, 'score', :score)
    end
  end

  it 'searches the address books without a mail index, and tells what it could not search' do
    with_fake do |fake, contacts|
      fake.contact('Mira', ['mira@x.example'])
      fake.contact('Bob', ['bob@x.example'], book: 'Work')
      page = contacts.search(query: 'mira', limit: 9)
      assert_equal ['mira@x.example'], page.hits.map(&:address)
      assert_equal([['mail index', :empty]], page.unsearched.map { _1.to_h.values })
      assert_raises(ThunderbirdDesktop::EmptyIndex) { contacts.search(query: 'nobody', limit: 9) }
      File.write(File.join(fake.profile.dir, 'abook-1.sqlite'), 'garbage' * 1000)
      fake.mail(from: 'eve@x.example', subject: 's')
      page = contacts.search(query: 'bob', limit: 9)
      assert_equal [[], [['Work', :unreadable]]], [page.hits, page.unsearched.map { _1.to_h.values }]
    end
  end

  it "shows Gloda's name for somebody only if no mail and no card has one" do
    with_fake do |fake, contacts|
      name = ->(query) { contacts.search(query:, limit: 9).hits.map(&:name) }
      me = ThunderbirdDesktop::Testing::FakeProfile::USER
      3.times { fake.mail(from: 'eve@x.example', cc: ['The Boss <jon@snow.example>'], subject: 'x') }
      3.times { fake.mail(from: me, to: ['jon@snow.example'], subject: 're', folder: 'Sent') }
      assert_equal ['The Boss'], name['jon']
      fake.mail(from: 'Jon Snow <jon@snow.example>', subject: 'hi')
      assert_equal ['Jon Snow'], name['jon']
      assert_equal([7], contacts.search(query: 'boss', limit: 9).hits.map(&:count)) # under any name
    end
  end

  it 'finds somebody on a card in their mails, whatever follows the header there' do
    with_fake do |fake, contacts|
      fake.contact('Tomas Berg', ['tomas@garden.example'])
      me = ThunderbirdDesktop::Testing::FakeProfile::USER
      add = lambda do |text, **people|
        fake.mail(from: me, subject: 'subj', folder: 'Sent', **people)
        write(fake, 'c4recipients', text)
      end
      add['tomas@garden.example Tomas Berg', to: ['tomas@garden.example']]
      add["#{me}, tomas@garden.example Tomas Berg", to: [me, 'tomas@garden.example']]
      add["tomas@garden.example, #{me} Tomas Berg", to: ['tomas@garden.example', me]]
      add["tomas@garden.example, 'me@example.com' <me@example.com> Tomas Berg", to: ['tomas@garden.example', me]]
      add["#{me} Tomas Berg", to: [me], cc: ['tomas@garden.example']]
      add['undisclosed-recipients: ; Tomas Berg', to: [], cc: ['tomas@garden.example']]
      add[' Tomas Berg', to: [], cc: ['tomas@garden.example']]
      %w[berg tomas].each do |query|
        assert_equal([['tomas@garden.example', 'Tomas Berg', 7, 7]],
                     contacts.search(query:, limit: 9).hits.map { [_1.address, _1.name, _1.count, _1.sent] })
      end
      # What follows can be more of the header, and the user's.
      add['tomas@garden.example, me@example.com (Me) Tomas Koskinen', to: ['tomas@garden.example', me]]
      add["#{me}, tomas@garden.example, #{me} Tomas Koskinen", to: [me, 'tomas@garden.example']]
      assert_empty contacts.search(query: 'koskinen', limit: 9).hits
      assert_equal(['me@example.com'], contacts.search(query: 'me', limit: 9).hits.map(&:address))
    end
  end

  # As in the row of a deleted mail that Gloda reused for another with its Message-ID.
  it 'gives the only recipient of a mail no names of more people' do
    with_fake do |fake, contacts|
      fake.mail(from: ThunderbirdDesktop::Testing::FakeProfile::USER, to: ['xen@x.example'], subject: 'subj',
                folder: 'Sent')
      write(fake, 'c4recipients', 'xen@x.example undefined Tomas Berg')
      %w[berg undefined].each { |query| assert_empty contacts.search(query:, limit: 9).hits }
      assert_equal([['xen@x.example', nil]],
                   contacts.search(query: 'xen', limit: 9).hits.map { [_1.address, _1.name] })
    end
  end

  # What Gloda has of odd headers, by spec/live/people_spec.rb.
  it 'finds nobody a mail can\'t be sent to, in To or Cc' do
    with_fake do |fake, contacts|
      { 'Recipients' => 'Recipients', 'Bill bill@odd.example' => '"bill bill"@odd.example',
        'jörg@odd.example' => "j\uFFFDrg@odd.example" }.each do |header, person|
        fake.mail(from: 'eve@x.example', cc: [person], subject: 'subj')
        fake.mail(from: 'eve@x.example', to: [person], subject: 'subj')
        write(fake, 'c4recipients', "#{header} undefined")
      end
      %w[recipients bill].each { |query| assert_empty contacts.search(query:, limit: 9).hits, query }
      assert_equal([['jörg@odd.example', 2]], # by the To
                   contacts.search(query: 'odd', limit: 9).hits.map { [_1.address, _1.count] })
    end
  end

  it "takes no address in a recipient's own name for a person of the mail" do
    { 'Ulla <ulla@old.example> <ulla@odd.example>' => 'ulla@odd.example',
      '"ulla@old.example" <ulla@odd.example>' => 'ulla@odd.example' }.each do |header, address|
      with_fake do |fake, contacts|
        fake.mail(from: 'eve@x.example', to: [address], subject: 'subj', folder: 'Sent')
        write(fake, 'c4recipients', "#{header} undefined")
        assert_equal([address], contacts.search(query: 'ulla', limit: 9).hits.map(&:address))
        assert_empty contacts.search(query: 'ulla@old.example', limit: 9).hits.map(&:address) - [address]
        assert_empty contacts.domains_sent_to(['old.example'])
      end
    end
  end

  it 'goes on without a mail whose people the index lacks' do
    with_fake do |fake, contacts|
      [nil, '', '{"43":'].each do |json|
        fake.mail(from: 'eve@x.example', to: ['ann@x.example'], subject: 'subj')
        SQLite3::Database.new(fake.profile.gloda_path) do |db|
          db.execute('UPDATE messages SET jsonAttributes = ? WHERE id = (SELECT max(id) FROM messages)', [json])
          db.execute('DELETE FROM messageAttributes')
        end
      end
      fake.mail(from: 'eve@x.example', to: ['ann@x.example'], cc: ['bob@x.example'], subject: 'subj', folder: 'Sent')
      %w[ann bob].each { |query| assert_equal([1], contacts.search(query:, limit: 9).hits.map(&:count)) }
      assert_equal %w[x.example], contacts.domains_sent_to(%w[x.example])
    end
  end

  it 'counts a mail to oneself once' do
    with_fake do |fake, contacts|
      me = ThunderbirdDesktop::Testing::FakeProfile::USER
      fake.mail(from: me, to: [me], cc: [me], subject: 'note', folder: 'Sent')
      assert_equal([[1, 1]], contacts.search(query: 'me', limit: 9).hits.map { [_1.count, _1.sent] })
      assert_equal ['example.com'], contacts.domains_sent_to(['example.com'])
    end
  end

  it 'finds an address with an apostrophe whole, in brackets or bare, and never its end alone' do
    with_fake do |fake, contacts|
      ["sean.o'brien@acme.example", "Seán <sean.o'brien@acme.example>"].each do |to|
        fake.mail(from: ThunderbirdDesktop::Testing::FakeProfile::USER, folder: 'Sent', subject: 'subj',
                  to: ['mira@lumo.example', to])
      end
      %w[sean brien].each do |query|
        assert_equal([["sean.o'brien@acme.example", 'Seán', 2]],
                     contacts.search(query:, limit: 5).hits.map { [_1.address, _1.name, _1.count] })
      end
    end
  end

  it 'finds a last recipient by a name in parentheses' do
    with_fake do |fake, contacts|
      fake.mail(from: 'eve@x.example', subject: 'subj', to: ['mira@lumo.example', 'bob@x.example'])
      add_card(fake, 'mira@lumo.example', 'Mira Koskinen')
      write(fake, 'c4recipients', 'mira@lumo.example, bob@x.example (Bob Lee) Mira Koskinen undefined')
      { 'lee' => 'bob@x.example', 'koskinen' => 'mira@lumo.example' }.each do |query, address|
        assert_equal [address], contacts.search(query:, limit: 5).hits.map(&:address)
      end
    end
  end

  it 'counts an author once whose name in the address book is their address' do
    with_authors('juha@inbox.example juha@inbox.example') do |contacts|
      assert_equal([[1, nil]], contacts.search(query: 'juha', limit: 5).hits.map { [_1.count, _1.name] })
    end
  end

  it "finds an author without a name in the mail by their card's, whole" do
    with_fake do |fake, contacts|
      insert_authors(fake, 'Ann <ann@x.example>, Beth <beth@x.example> undefined', 'salo@inbox.example Salo, Juha')
      add_card(fake, 'salo@inbox.example', 'Salo, Juha')
      assert_equal([['salo@inbox.example', 'Salo, Juha']],
                   contacts.search(query: 'juha', limit: 5).hits.map { [_1.address, _1.name] })
      assert_empty contacts.search(query: 'beth', limit: 5).hits # nor Ann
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
      cand = contacts.search(query: 'martin@other.example', limit: 10).hits.first
      assert_equal 'martin@other.example', cand.address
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

  it 'names the domains that the user has sent mail to, not those that only wrote to them' do
    with_contacts do |contacts|
      # other.example and synergi.so only ever wrote to the user.
      assert_equal %w[vysny.me acme.com],
                   contacts.domains_sent_to(%w[vysny.me acme.com other.example synergi.so ghost.example])
      # A substring of a Sent recipient's domain is not that domain.
      assert_empty contacts.domains_sent_to(%w[acme.co vysny.me.evil.example])
      assert_empty contacts.domains_sent_to([])
    end
  end

  it 'sees the people in a Cc, once per mail' do
    with_fake do |fake, contacts|
      me = ThunderbirdDesktop::Testing::FakeProfile::USER
      ilse = 'Ilse Bergström <Ilse@berg.example>'
      fake.mail(from: me, to: ['Jon <jon@acme.example>'], cc: [ilse, 'bob@x.example'], subject: 'a', folder: 'Sent')
      fake.mail(from: 'Jon <jon@acme.example>', to: [me, ilse], cc: [ilse], subject: 'b')
      fake.mail(from: ilse, to: [me], cc: ['eve@ilse.example.com'], subject: 'c')

      found = ->(query) { contacts.search(query:, limit: 9).hits.map { [_1.address, _1.name, _1.count, _1.sent] } }
      assert_equal [['ilse@berg.example', 'Ilse Bergström', 3, 1]], found['ilse bergstrom']
      assert_equal [['bob@x.example', nil, 1, 1]], found['bob']
      assert_equal found['ilse bergstrom'], found['bergst il'], 'the start of a word is enough, in a Cc as in a To'
      assert_empty found['strom'], 'its end is not'

      # The user wrote to Ilse and Bob; Eve is in a mail they received, and their own address is an author's.
      assert_equal %w[berg.example x.example],
                   contacts.domains_sent_to(%w[berg.example ilse.example.com x.example rg.example example.com])
      # An author is none of the mail's recipients.
      assert_equal 2, contacts.search(query: 'jon', limit: 9).hits.first.count
    end
  end

  it "sees somebody in a Cc whose address is the end of the author's" do
    with_fake do |fake, contacts|
      fake.mail(from: 'Hanna <hanna@acme.example>', cc: ['Anna Berg <anna@acme.example>'], subject: 'a',
                folder: 'Sent')
      assert_equal ['anna@acme.example'], contacts.search(query: 'anna', limit: 9).hits.map(&:address)
      assert_equal ['acme.example'], contacts.domains_sent_to(['acme.example'])
    end
  end

  # Yields the contacts over mail with these author texts, oldest first.
  def with_authors(*authors)
    with_fake do |fake, contacts|
      insert_authors(fake, *authors)
      yield contacts
    end
  end

  it 'cannot tell the domains sent to when no Sent-folder mail is indexed' do
    with_authors('Martin Vysny <martin@vysny.me>') do |contacts|
      assert_nil contacts.domains_sent_to(%w[vysny.me])
    end
  end

  it 'finds an address whose .com more messages share than it scans' do
    others = Array.new(described_class::SCAN + 1) { |i| "S#{i} <s#{i}@b#{i}.com>" }
    with_authors(*others, 'Jon Snow <jon@acme.com>') do |contacts|
      assert_equal(['jon@acme.com'], contacts.search(query: 'jon@acme.com', limit: 5).hits.map(&:address))
    end
  end

  it 'keeps a "Last, First" name whole, quoted or not' do
    with_recipients('"Koskinen, Mira" <mk@x.example>',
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

  # Yields the contacts over mail with each of these +To+ headers, whose people Gloda knows by their address alone.
  def with_recipients(*headers)
    with_fake do |fake, contacts|
      headers.each do |header|
        to = header.scan(described_class::EMAIL_RE)
        fake.mail(from: 'sender@y.example', to:, subject: 'subj')
        write(fake, 'c4recipients', header + (' undefined' * to.uniq.size))
      end
      yield contacts
    end
  end

  # @return [Hash{String => Array}] per query, the addresses and names it finds in the +To+ header.
  def found_in(header, *queries)
    with_recipients(header) do |contacts|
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

  it 'looks through a mail to thousands for a domain in no time' do
    with_fake do |fake, contacts|
      to, cc = %w[a b].map { |name| Array.new(5000) { "#{name}#{_1}@evil.example" } }
      fake.mail(from: 'eve@evil.example', to:, cc:, subject: 'subj', downloaded: false) # quicker to write
      fake.mail(from: ThunderbirdDesktop::Testing::FakeProfile::USER, to: ['ann@x.example'], subject: 'subj',
                folder: 'Sent')
      contacts.domains_sent_to(['y.example']) # copies the index
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      assert_equal ['x.example'], contacts.domains_sent_to(['evil.example', 'x.example'])
      assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 2
    end
  end

  it 'finds somebody by the start of each word of their name or address, and by no other part' do
    with_fake do |fake, contacts|
      found = ->(query) { contacts.search(query:, limit: 9).hits.map(&:address) }
      fake.mail(from: 'Mira Koskinen <mira@lumo.example>', subject: 'hi',
                to: ['Johannes Berg <jb@garden.example>', 'Ann Müller <ann@x.example>'],
                cc: ['Pia Lindström <pl@y.example>'])
      ['kosk', 'mira kosk', 'KOS mi', 'mira@lum', 'mira@lumo.ex', 'm k l e'].each do |query|
        assert_equal ['mira@lumo.example'], found[query], query
      end
      ['johan', 'berg gard'].each { |query| assert_equal ['jb@garden.example'], found[query], query }
      %w[mull MÜ ann].each { |query| assert_equal ['ann@x.example'], found[query], query }
      ['linds', 'pia lindst y.ex'].each { |query| assert_equal ['pl@y.example'], found[query], query }
      ['oskinen', 'mira oskinen', 'nes', 'johannes erg', 'pia strom', 'ann berg'].each do |query|
        assert_empty found[query], query # the last are two people
      end
    end
  end

  # FTS5 takes only a letter's first accent off, and an ß for no ss.
  it 'finds by all words somebody whom the index has by one of them' do
    with_authors('Nguyễn Văn <nv@x.example>', 'Jan Strauß <js@x.example>', 'हिन्दी <h@x.example>') do |contacts|
      { 'nguyen van' => 'nv@x.example', 'jan strauss' => 'js@x.example', 'हिन्दी' => 'h@x.example' }.each do |q, who|
        assert_equal([who], contacts.search(query: q, limit: 5).hits.map(&:address))
      end
    end
  end

  it 'finds somebody in a Cc by a word of their name and one of their address' do
    with_fake do |fake, contacts|
      fake.mail(from: 'eve@x.example', to: [], cc: ['Ilse <ilse@berg.example>'], subject: 'subj')
      assert_equal(['ilse@berg.example'], contacts.search(query: 'ils berg.ex', limit: 5).hits.map(&:address))
    end
  end

  it 'finds everybody by a short start that more mails have than it scans' do
    with_fake do |fake, contacts|
      long = 'word ' * 50
      fake.mail(from: 'Jon Snow <snow@x.example>', to: ['a@x.example'], cc: ['Jon Lee <lee@x.example>'], subject: 's',
                body: long)
      fake.mail(from: 'Jonna <jonna@x.example>', to: ['a@x.example'], subject: 's', body: long)
      (described_class::SCAN + 1).times do
        fake.mail(from: 'Jonathan <jonathan@jon-a.example>', to: [], cc: ['jonas@jon-b.example'], subject: 's')
      end
      %w[jo jon].each do |query|
        assert_equal %w[jonas@jon-b.example jonathan@jon-a.example jonna@x.example lee@x.example snow@x.example],
                     contacts.search(query:, limit: 9).hits.map(&:address).sort, query
      end
    end
  end

  it 'finds somebody by the start of two words that more mails have in two people than it scans' do
    with_fake do |fake, contacts|
      # Gloda knows him by his address alone.
      fake.mail(from: 'jk@x.example', subject: 's')
      fake.mail(from: 'Jon Snow <jk@x.example>', subject: 's', body: 'word ' * 50)
      # Both ways round, or he would rank first as the only author with one of the words.
      two = %w[joan@x.example snow@y.example]
      (described_class::SCAN + 2).times { |i| fake.mail(from: two[i % 2], to: [two[i % 2 - 1]], subject: 's') }
      assert_equal(['jk@x.example'], contacts.search(query: 'jo sn', limit: 9).hits.map(&:address))
    end
  end

  it 'finds nobody of a deleted mail' do
    with_fake do |fake, contacts|
      fake.mail(from: 'Ann <ann@x.example>', to: ['Bob <bob@x.example>'], cc: ['Cid <cid@x.example>'], subject: 's')
      SQLite3::Database.new(fake.profile.gloda_path) { |db| db.execute('UPDATE messages SET deleted = 1') }
      fake.mail(from: 'eve@x.example', subject: 's')
      %w[ann bob cid].each { |query| assert_empty contacts.search(query:, limit: 9).hits, query }
    end
  end

  it 'finds nobody by a lone vowel mark, which is no word without its letter' do
    with_authors('Ann <ann@x.example>') { |contacts| assert_empty contacts.search(query: "\u0650", limit: 9).hits }
  end

  it 'finds one of thousands in a Cc in no time' do
    with_fake do |fake, contacts|
      cc = Array.new(10_000) { "Ann B#{_1} <a#{_1}@x.example>" }
      fake.mail(from: 'eve@x.example', to: [], cc:, subject: 's', downloaded: false) # quicker to write
      contacts.search(query: 'nobody', limit: 1) # copies the index
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      assert_equal(['a9999@x.example'], contacts.search(query: 'ann b9999', limit: 5).hits.map(&:address))
      assert_equal 5, contacts.search(query: 'ann', limit: 5).hits.size
      assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 2
    end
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
