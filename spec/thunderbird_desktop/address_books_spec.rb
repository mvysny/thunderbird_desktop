# frozen_string_literal: true

require 'tmpdir'
require 'sqlite3'

describe ThunderbirdDesktop::AddressBooks do
  before do
    @dir = Dir.mktmpdir
    @fake = ThunderbirdDesktop::Testing::FakeProfile.new("#{@dir}/profile")
    @books = described_class.new(profile: @fake.profile, cache_dir: "#{@dir}/cache")
  end

  after { FileUtils.rm_rf(@dir) }

  # @return [Array<Array>] each card's name and addresses.
  def cards = @books.read.first.map { [_1.name, _1.addresses] }

  # @return [Array<Array>] the name of each book that can't be read, and why.
  def unsearched = @books.read.last.map { _1.to_h.values }

  # Adds a card with these properties to the Personal Address Book.
  def add(**properties)
    @fake.contact('First', ['first@x.example']) unless File.exist?("#{@dir}/profile/abook.sqlite")
    SQLite3::Database.new("#{@dir}/profile/abook.sqlite") do |db|
      properties.each { |name, value| db.execute('INSERT INTO properties VALUES (?,?,?)', ['new', name.to_s, value]) }
    end
  end

  # As Thunderbird 162 and 153.7 ESR wrote them.
  it 'reads every address of a card, and its name' do
    vcard = <<~VCARD.gsub("\n", "\r\n")
      BEGIN:VCARD
      ITEM1.EMAIL;TYPE=INTERNET,pref:ilse@one.example
      EMAIL;TYPE="a:b;c":Two@x.exa
       mple#{' '}
      NOTE:EMAIL:no@x.example\nEMAIL:no@x.example
       EMAIL:no@x.example
      X-EMAIL:no@x.example
      ITEM2.EMAIL:three@x.exa
      \tmple
      END:VCARD
    VCARD
    add(FirstName: 'Ilse', LastName: 'Berg', PrimaryEmail: 'ilse@one.example', _vCard: vcard)
    assert_equal ['Ilse Berg', %w[ilse@one.example two@x.example three@x.example]], cards.last
  end

  it 'reads a card without a vCard, of an old Thunderbird' do
    add(DisplayName: 'Ilse', PrimaryEmail: 'a@x.example', SecondEmail: 'b@x.example')
    assert_equal ['Ilse', %w[a@x.example b@x.example]], cards.last
  end

  it 'reads the books in prefs.js, but no LDAP directory, no other file and none outside the profile' do
    @fake.contact('Own', ['own@x.example'], book: 'Friends')
    @fake.contact('Gone', ['gone@x.example'], book: 'Gone')
    @fake.contact('Collected', ['c@x.example'], book: 'Collected Addresses')
    prefs = File.read(@fake.profile.prefs_path).gsub(/.*book2\.dirType.*\n/, '').sub(', 101', ', 102')
    File.write(@fake.profile.prefs_path, prefs + <<~JS)
      user_pref("ldap_2.servers.out.dirType", 101);
      user_pref("ldap_2.servers.out.description", "Out");
      user_pref("ldap_2.servers.out.filename", "../abook.sqlite");
      user_pref("ldap_2.servers.odd.dirType", 101);
      user_pref("ldap_2.servers.odd.description", "Odd");
      user_pref("ldap_2.servers.odd.filename", 5);
      user_pref("ldap_2.servers.again.dirType", 101);
      user_pref("ldap_2.servers.again.filename", "abook-1.sqlite");
      user_pref("ldap_2.servers.new.dirType", 101);
      user_pref("ldap_2.servers.new.filename", "abook-9.sqlite");
    JS
    assert_equal %w[Own Collected], cards.map(&:first)
    assert_equal [['Out', :unreadable], ['Odd', :unreadable]], unsearched
  end

  it 'sees a change, and deletes its copy of a book that was removed' do
    @fake.contact('Own', ['own@x.example'], book: 'Friends')
    assert_equal 1, cards.size
    @fake.contact('Mira', ['mira@x.example'], book: 'Friends')
    assert_equal 2, cards.size
    File.write(@fake.profile.prefs_path, '')
    assert_empty cards
    assert_empty Dir.glob("#{@dir}/cache/**/*.sqlite")
  end

  it 'goes on without a book that Thunderbird keeps writing to' do
    @fake.contact('Own', ['own@x.example'])
    File.write("#{@dir}/profile/abook.sqlite-journal", '')
    assert_equal [['Personal Address Book', :busy]], unsearched
    names = Array.new(9) { |i| "Book #{i}" }
    names.each { |name| @fake.contact('Own', ['own@x.example'], book: name) }
    Dir.glob("#{@dir}/profile/abook-*.sqlite").each { |book| File.write("#{book}-journal", '') }
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    assert_equal ['Personal Address Book', *names], unsearched.map(&:first)
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 1
  end

  it 'takes a book whose file is still empty for one without cards' do
    @fake.contact('Own', ['own@x.example'])
    File.write("#{@dir}/profile/history.sqlite", '')
    assert_equal [%w[Own], []], [cards.map(&:first), unsearched]
  end

  it 'goes on without a book that is no SQLite file, or that cannot be copied' do
    @fake.contact('Own', ['own@x.example'])
    File.write("#{@dir}/profile/history.sqlite", 'x' * 10)
    unreadable = ['Collected Addresses', :unreadable]
    assert_equal [%w[Own], [unreadable]], [cards.map(&:first), unsearched]
    # A folder in the copy's place.
    FileUtils.mkdir_p("#{@dir}/other/a/abook.sqlite/abook.sqlite")
    @books = described_class.new(profile: @fake.profile, cache_dir: "#{@dir}/other")
    assert_equal [['Personal Address Book', :unreadable], unreadable], unsearched
  end

  it 'takes no harm from a hostile card, however long' do
    long = 1_000_000
    add(DisplayName: "Eve\r\nBcc: #{'ü' * long}\0", PrimaryEmail: "a@x.example\nb@x.example",
        _vCard: "\nEMAIL:<a@x.example>\nEMAIL:a\0@x.example\nEMAIL:#{'a' * long}@x.example")
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    ['EMAIL', "\nEMAIL", "\nEMAIL;\"", "\n EMAIL", "\r\n ", '"', "\nA.EMAIL;A=\"\""].each do |text|
      assert_empty @books.send(:emails, text * (long / text.size)), text
    end
    name, addresses = cards.last
    assert_empty addresses
    assert_match(/\AEve Bcc: ü+\z/, name)
    assert_operator name.size, :<=, 1000
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 5
  end
end
