# frozen_string_literal: true

require 'tmpdir'
require_relative 'live_helper'
require_relative '../../dev/testbed'

# Whom a mail is from and to, by the index that this machine's own Thunderbird built:
# odd headers, and names from the address book, which Gloda mixes into its text of them.
#
# Not on a snap, as mailbox_spec.rb.
describe 'the people of a mail the installed Thunderbird indexed',
         skip: LiveThunderbird::SNAP && "a snap can't open a profile in /tmp" do
  def self.encoded(name) = "=?UTF-8?B?#{[name].pack('m0')}?="

  me = 'Alex Novak <alex@novak.example>'
  # The headers of each sent mail, by its subject.
  sent = {
    'bare' => { To: 'tomas@garden.example' },
    'address on a card' => { To: 'pia@lind.example' },
    'comma on a card' => { To: 'petra@lind.example' },
    'brackets on a card' => { To: 'mira@brackets.example' },
    'parentheses on a card' => { To: 'mira@parentheses.example' },
    'own address on a card' => { To: 'ida@own.example' },
    'empty card' => { To: 'otto@empty.example' },
    'space before a name' => { To: "#{encoded(' Jana Virtánen')} <jana@pottery.example>" },
    'no address' => { To: 'Recipients', Bcc: 'noor@haddad.example, tomas@garden.example' },
    'quoted group' => { To: '"Undisclosed recipients":;', Bcc: 'noor@haddad.example, tomas@garden.example' },
    'no To' => { Bcc: 'noor@haddad.example, tomas@garden.example' },
    'space in an address' => { To: 'tomas@garden.example, Bob <"bob lee"@odd.example>' },
    'comment before' => { To: 'tomas@garden.example, (Bo Lee) bo@odd.example' },
    'comment after' => { To: 'tomas@garden.example, bea@odd.example (Bea (work) Lee)' },
    'mailto' => { To: 'tomas@garden.example, <mailto:ben@odd.example>' },
    'name is the address' => { To: "tomas@garden.example, 'eve@odd.example' <eve@odd.example>" },
    'no brackets' => { To: 'tomas@garden.example, Bill bill@odd.example' },
    'outside ASCII' => { To: 'tomas@garden.example, jörg@bücher.example' },
    'full group' => { To: 'Team: gus@odd.example, Hal <hal@odd.example>;' },
    'address in a name' => { To: "#{encoded('Ulla <ulla@old.example>')} <ulla@odd.example>" },
    'spaces in an address' => { To: 'Abe <abe @ odd.example>' },
    'empty group at the end' => { To: 'tomas@garden.example, Team: ;' },
    'to a list' => { To: 'dev@lists.example' },
    'to a list with a List-Post' => { To: 'ops@lists.example' },
    'reply to a list with a List-Post' => { To: 'Jon Snow via Ops <ops@lists.example>' },
    'reply to a list with a poster without a name' => { To: %("'jon@snow.example' via Ops" <ops@lists.example>) },
    'to somebody named by a stranger' => { To: 'kim@snow.example' },
    'myself too' => { To: "tomas@garden.example, #{me}", Cc: 'Tomas <tomas@garden.example>' },
    'later card' => { To: 'lena@later.example' },
    'later card, edited' => { To: 'lea@later.example' },
    'renamed card' => { To: 'rolf@renamed.example' }
  }
  # And of each one received.
  received = {
    'author with an address' => { From: 'juha@inbox.example', To: me },
    'author with a comma' => { From: 'salo@inbox.example', To: me },
    'author with a later card' => { From: 'late@later.example', To: me },
    'two authors' => { From: 'Ann One <ann@two.example>, Beth Two <beth@two.example>', To: me },
    # As a list rewrites the From of a sender whose domain has DMARC.
    'list' => { From: 'Jon Snow via Dev <dev@lists.example>', To: 'Dev <dev@lists.example>' },
    'another to the list' => { From: 'Zoe <zoe@member.example>', To: 'Dev <dev@lists.example>' },
    'list with a List-Post' => { From: 'Jon Snow via Ops <ops@lists.example>', To: 'Ops <ops@lists.example>',
                                 'List-Post': '<mailto:ops@lists.example>' },
    'another to that' => { From: 'Nell Frost <nell@member.example>', To: 'Ops <ops@lists.example>',
                           'List-Post': '<https://lists.example/ops>, <mailto:ops@lists.example>' },
    'list without its List-Post' => { From: 'Jon Snow via Ops <ops@lists.example>', To: me },
    'member' => { From: 'Jon Snow <jon@snow.example>', To: me },
    'to the member' => { From: 'Zoe <zoe@member.example>', To: 'jon@snow.example' },
    'stranger' => { From: 'eve@evil.example', To: me, Cc: 'The Boss <kim@snow.example>' },
    'named by a stranger' => { From: 'Kim Snow <kim@snow.example>', To: me }
  }
  cards = {
    'tomas@garden.example' => 'Tomas Berg', 'pia@lind.example' => 'Pia Lind <pia@old.example>',
    'petra@lind.example' => 'Lind, petra@old.example', 'mira@brackets.example' => 'Mira <Lumo>',
    'mira@parentheses.example' => '(old) Mira', 'ida@own.example' => 'Ida Own <ida@own.example>',
    'otto@empty.example' => '', 'rolf@renamed.example' => 'Rolf First',
    'juha@inbox.example' => 'juha@old.example', 'salo@inbox.example' => 'Salo, Juhani'
  }

  # @param subject [String]
  # @return [String] its +Message-ID+.
  def id(subject) = "#{subject.delete(',').tr(' ', '-')}@novak.example"

  # @param mails [Hash{String => Hash{Symbol => String}}] headers by subject.
  # @return [Array<String>] the mails' sources.
  def sources(mails)
    mails.each_with_index.map do |(subject, headers), i|
      lines = { From: 'Alex Novak <alex@novak.example>', **headers, Subject: subject, 'Message-ID': "<#{id(subject)}>",
                Date: format('Thu, 03 Dec 2026 08:%02d:00 +0200', i) }
      "#{lines.map { |name, value| "#{name}: #{value}\n" }.join}\nHello."
    end
  end

  # @param subject [String]
  # @return [String] what +Hit#to+ and +Message#to+ both say.
  def to(subject)
    hit = @reader.mail.search(subject:, limit: 9).hits.find { _1.id == id(subject) }
    assert_equal hit.to, @reader.mail.read(hit.id).to
    hit.to
  end

  # @param query [String]
  # @return [Array<Array>] the contacts found: address, name, how many mails, and how many the user sent.
  def people(query)
    @reader.contacts.search(query:, limit: 9).hits.map { [_1.address, _1.name, _1.count, _1.sent] }
  end

  before(:context) do
    @home = Dir.mktmpdir('thunderbird-live-')
    # Indexed only once the cards have changed.
    after = { 'afterwards' => { From: 'late@later.example', To: 'lena@later.example, rolf@renamed.example' },
              'to her alone' => { To: 'lena@later.example' }, 'to her and me' => { To: "lena@later.example, #{me}" },
              'only a Cc' => { Cc: 'lena@later.example' }, 'again' => { To: 'rolf@renamed.example' },
              'after the edit' => { To: 'lea@later.example' } }
    account = Testbed::Account.new(
      address: 'alex@novak.example', name: 'Alex Novak',
      folders: { 'INBOX' => received, 'Sent' => sent, 'Trash' => after }.transform_values { sources(_1) },
      special_use: { 'Sent' => '\Sent', 'Trash' => '\Trash' }
    )
    @testbed = Testbed.start(home: @home, account:, cards:, **LiveThunderbird.confinement(@home))
    profile = ThunderbirdDesktop::Profile.discover(profile_dir: @testbed.profile_dir)
    @reader = ThunderbirdDesktop.open(profile:, cache_dir: "#{@home}/snapshot")
  end

  after(:context) do
    @reader&.close
    @testbed&.stop
    FileUtils.rm_rf(@home)
  end

  it 'shows the To header whole, and no name from the address book' do
    decoded = { 'space before a name' => ' Jana Virtánen <jana@pottery.example>', 'no To' => '',
                'address in a name' => 'Ulla <ulla@old.example> <ulla@odd.example>' }
    expected = sent.to_h { |subject, headers| [subject, decoded[subject] || headers[:To]] }
    assert_equal(expected, sent.to_h { |subject, _| [subject, to(subject)] })
  end

  # What design/thunderbird.md says of Gloda's own rows.
  it 'has the people of each header in its index, under the names on their cards' do
    gloda = ThunderbirdDesktop::Gloda.new(gloda_path: "#{@testbed.profile_dir}/global-messages-db.sqlite",
                                          cache_dir: "#{@home}/rows")
    rows = Hash.new { |hash, subject| hash[subject] = Hash.new { |headers, name| headers[name] = [] } }
    gloda.with_fresh_db do |db|
      db.execute(<<~SQL).each { |subject, header, *person| rows[subject][header] << person }
        SELECT c.c1subject, d.name, i.value, p.name
        FROM messages m JOIN messagesText_content c ON c.docid = m.id
        CROSS JOIN attributeDefinitions d CROSS JOIN json_each(m.jsonAttributes, '$."' || d.id || '"') person
        JOIN identities i ON i.id = person.value JOIN contacts p ON p.id = i.contactID
        WHERE d.extensionName = 'built-in' AND d.name IN ('from', 'to', 'cc', 'bcc', 'recipients', 'mailing-list')
      SQL
    end
    alex = ['alex@novak.example', 'Alex Novak']
    tomas = ['tomas@garden.example', 'Tomas Berg']
    assert_equal({ 'from' => [alex], 'to' => [alex, tomas], 'cc' => [tomas], 'recipients' => [tomas] },
                 rows['myself too'].transform_values(&:sort))
    assert_equal [tomas, ['noor@haddad.example'] * 2], rows['no To']['bcc']
    assert_equal [['pia@lind.example', 'Pia Lind <pia@old.example>']], rows['address on a card']['to']
    assert_equal [['salo@inbox.example', 'Salo, Juhani']], rows['author with a comma']['from']
    assert_equal [%w[Recipients Recipients]], rows['no address']['to']
    ops = [['ops@lists.example', 'Jon Snow via Ops']]
    assert_equal([ops, ops, []], ['list with a List-Post', 'another to that', 'list'].map { rows[_1]['mailing-list'] })
    assert_includes rows['no brackets']['to'], ['"bill bill"@odd.example'] * 2
    assert_includes rows['outside ASCII']['to'], ["j\uFFFDrg@b\uFFFDcher.example"] * 2
  ensure
    gloda&.close
  end

  it "finds a recipient by the name on their card, at the mail's address" do
    # Ten in To, one of them also in its Cc, and three in Bcc.
    assert_equal [['tomas@garden.example', 'Tomas Berg', 13, 13]], people('berg')
    assert_equal [['pia@lind.example', 'Pia Lind pia@old.example', 1, 1]], people('pia')
    assert_equal [['petra@lind.example', 'Lind, petra@old.example', 1, 1]], people('petra')
    assert_equal [['mira@brackets.example', 'Mira Lumo', 1, 1]], people('lumo')
    assert_equal [['mira@parentheses.example', '(old) Mira', 1, 1]], people('old mira')
    assert_equal [['otto@empty.example', nil, 1, 1]], people('otto')
  end

  it "finds a list with a List-Post by no poster's name, and shows a stranger's name for nobody who has another" do
    assert_equal [['dev@lists.example', 'Jon Snow via Dev', 3, 1], ['jon@snow.example', 'Jon Snow', 2, 0]],
                 people('jon snow')
    # That other list has no List-Post.
    assert_equal %w[jon@snow.example dev@lists.example], people('jon@snow.example').map(&:first)
    assert_equal [['ops@lists.example', 'Ops', 6, 3]], people('ops')
    assert_equal [['nell@member.example', 'Nell Frost', 1, 0]], people('nell')
    assert_equal [['kim@snow.example', 'Kim Snow', 3, 1]], people('kim')
    assert_equal [['kim@snow.example', 'The Boss', 3, 1]], people('boss')
  end

  it 'finds somebody in an address book by any name and address on their card, with mail or without' do
    @testbed.add_book('Friends', <<~VCARD.gsub("\n", "\r\n"))
      BEGIN:VCARD
      VERSION:3.0
      FN:Grandma Berg
      N:Berg;Ilse;;;
      NICKNAME:Nana
      item1.EMAIL;type=INTERNET;type=pref:ilse@berg.example
      EMAIL:Tomas@garden.example
      item2.EMAIL:ilse.the.third.address.of.a.card.is.only.in.its.vcard@folded.exam
       ple
      END:VCARD
    VCARD
    found = @reader.contacts.search(query: 'nana', limit: 9)
    assert_empty found.unsearched
    third = 'ilse.the.third.address.of.a.card.is.only.in.its.vcard@folded.example'
    # The Personal Address Book's name for him comes first.
    assert_equal [['tomas@garden.example', 'Tomas Berg', 13, 13], [third, 'Grandma Berg', 0, 0],
                  ['ilse@berg.example', 'Grandma Berg', 0, 0]], people('nana')
    assert_equal found.hits, @reader.contacts.search(query: 'ilse folded', limit: 9).hits
  end

  it 'finds an author by the name on their card' do
    assert_equal [['juha@inbox.example', 'juha@old.example', 1, 0]], people('juha old')
    assert_equal [['salo@inbox.example', 'Salo, Juhani', 1, 0]], people('juhani')
    assert_equal [['ann@two.example', 'Ann One', 1, 0]], people('ann')
    assert_empty people('beth') # Gloda takes the first author
  end

  it 'finds the recipients of odd headers' do
    assert_equal [['jana@pottery.example', 'Jana Virtánen', 1, 1]], people('jana')
    assert_equal [['"bob lee"@odd.example', 'Bob', 1, 1], ['bea@odd.example', '(Bea (work) Lee)', 1, 1],
                  ['bo@odd.example', '(Bo Lee)', 1, 1]], people('lee')
    assert_equal [['ben@odd.example', nil, 1, 1]], people('ben')
    assert_equal [['ulla@odd.example', 'Ulla', 1, 1]], people('ulla')
    assert_equal %w[gus@odd.example], people('gus').map(&:first)
    assert_equal [['"bob lee"@odd.example', 'Bob', 1, 1]], people('bob')
    assert_equal [['jörg@bücher.example', nil, 1, 1]], people('jörg')
    # No addresses, though Gloda has "bill bill"@odd.example.
    assert_empty people('recipients')
    assert_empty people('bill')
  end

  it 'counts the domains of recipients alone as written to' do
    domains = %w[garden.example haddad.example odd.example novak.example old.example inbox.example two.example]
    assert_equal %w[garden.example haddad.example odd.example novak.example], @reader.contacts.domains_sent_to(domains)
  end

  # Nested, as RSpec runs these after all of the above, whose mailbox they change.
  describe 'once their cards have changed' do
    before(:context) do
      @testbed.add_cards('lena@later.example' => 'Lena Virta', 'late@later.example' => 'Lars Salo',
                         'lea@later.example' => 'Lea Later', 'rolf@renamed.example' => 'Rolf Second')
      @testbed.add_cards('lea@later.example' => 'Lea Edited')
      @testbed.include_in_search('Trash')
    end

    it 'still shows no name from the address book' do
      assert_equal 'lena@later.example, rolf@renamed.example', to('afterwards')
      assert_equal 'rolf@renamed.example', to('renamed card')
    end

    # The mail to him alone, which is from the user: Gloda then has his old name again.
    it 'finds somebody by the name on their card, or by the old one that Gloda has' do
      rolf = [['rolf@renamed.example', 'Rolf Second', 3, 1]]
      ['second', 'rolf first'].each { |query| assert_equal rolf, people(query) }
    end

    # Gloda takes no note of a new card of somebody it knows already, only of a change to it.
    it 'finds a recipient by the name on a card added after their first mail' do
      assert_equal [['lena@later.example', 'Lena Virta', 5, 1], ['jana@pottery.example', 'Jana Virtánen', 1, 1]],
                   people('virta')
      assert_equal [['lea@later.example', 'Lea Edited', 2, 1]], people('edited')
    end

    it 'finds an author by a card however late it was added' do
      assert_equal [['late@later.example', 'Lars Salo', 2, 0]], people('lars')
    end
  end
end
