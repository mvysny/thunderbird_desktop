# frozen_string_literal: true

require 'tmpdir'

# What Thunderbird writes for each of these headers is spec/live/people_spec.rb's to check.
describe ThunderbirdDesktop::Gloda::People do
  # @param people [Hash{String => String}] names by address, those in +To+.
  # @param others [Hash{String => String}] and those in +Cc+ and +Bcc+.
  def mail_to(people, others = {})
    to, copied = [people, others].map do |persons|
      persons.map { |address, name| described_class::Person.new(address:, name:) }
    end
    described_class.new(author: nil, to:, added: to + copied)
  end

  # @param addresses [Array<String>] of people whose name Gloda doesn't have.
  def nameless(*addresses) = addresses.to_h { [_1, _1] }

  # @param address [String]
  # @param name [String]
  def mail_from(address, name = address)
    author = described_class::Person.new(address:, name:)
    described_class.new(author:, to: [], added: [])
  end

  it "ends a header where the names of the mail's people start" do
    to = '"Koskinen, Mira" <Mira@lumo.example>, Virtánen, Jana <jana@pottery.example>, tomas@garden.example'
    people = mail_to({ 'mira@lumo.example' => 'Koskinen, Mira', 'jana@pottery.example' => 'Virtánen, Jana',
                       'tomas@garden.example' => 'tomas@garden.example' },
                     { 'ilse@berg.example' => 'Ilse Berg', 'pia@lind.example' => 'pia@old.example' })
    assert_equal to, people.to_header("#{to} Koskinen, Mira undefined undefined Ilse Berg pia@old.example").text
    assert_equal to, people.to_header("#{to} undefined undefined  undefined undefined").text # an empty card
  end

  it 'keeps a header whole, however it writes the last recipient' do
    { "sean.o'brien@acme.example" => "sean.o'brien@acme.example",
      "Seán <sean.o'brien@acme.example>" => "sean.o'brien@acme.example",
      "'bob@x.example'" => 'bob@x.example', 'bob@x.example (Bob (work) Lee)' => 'bob@x.example',
      '(Bob Lee) bob@x.example' => 'bob@x.example', 'Bob < bob@x.example >' => 'bob@x.example',
      '"john..doe"@docomo.example' => '"john..doe"@docomo.example',
      'Bob <"bob lee"@x.example>' => '"bob lee"@x.example',
      'Bob bob@x.example' => '"bob bob"@x.example', '<mailto:bob@x.example>' => 'bob@x.example',
      'Team: bob@x.example;' => 'bob@x.example', "'bob@x.example' <bob@x.example>" => 'bob@x.example',
      '"Bob (bob@x.example)" <bob@x.example>' => 'bob@x.example',
      'jörg@bücher.example' => "j\uFFFDrg@b\uFFFDcher.example",
      'Bob <bob@old.example> <bob@x.example>' => 'bob@x.example', 'Recipients' => 'Recipients' }.each do |last, address|
      to = "Mira <mira@lumo.example>, #{last}"
      people = mail_to({ **nameless(address), 'mira@lumo.example' => 'Mira Koskinen' }, nameless('b@y.example'))
      assert_equal to, people.to_header("#{to} undefined Mira Koskinen undefined").text
      # With a card that came later, whose name Gloda's rows don't have.
      assert_equal to, people.to_header("#{to} undefined Mira Koskinen Later <b@old.example>").text
    end
  end

  it "tells a card's name from a part of the header" do
    ['Mira <Lumo>', '(old) Mira', 'Mira, m@old.example', 'Mira <m@x.example>', 'm@x.example', 'M :;'].each do |name|
      assert_equal 'm@x.example', mail_to({ 'm@x.example' => name }).to_header("m@x.example #{name}").text, name
    end
    # Known by a part of it, as by her first mail.
    assert_equal 'mira@x.example, tomas@x.example',
                 mail_to({ 'mira@x.example' => 'Koskinen', **nameless('tomas@x.example') })
                   .to_header('mira@x.example, tomas@x.example Mira Koskinen undefined').text
    # Another's address has hers in it.
    assert_equal 'hanna@x.example, anna@x.example',
                 mail_to(nameless('hanna@x.example', 'anna@x.example'))
                   .to_header('hanna@x.example, anna@x.example Hanna Later undefined').text
  end

  it 'keeps only the header of a mail to nobody but a Bcc' do
    { 'Noor' => 'Noor', 'Noor <n@old.example>' => 'n@x.example' }.each do |card, known|
      people = mail_to({}, { 'n@x.example' => known })
      ['undisclosed-recipients: ;', 'Nezverejnení príjemcovia:;', '"Undisclosed recipients":;', ''].each do |to|
        assert_equal to, people.to_header("#{to} #{card}").text
      end
    end
  end

  it "tells the author's name in the address book" do
    { 'juha@x.example Juha Salo' => 'Juha Salo', 'Juha <juha@x.example> Salo, Juha' => 'Salo, Juha',
      'juha@x.example juha@old.example' => 'juha@old.example', 'juha@x.example undefined' => nil,
      'Juha <juha@x.example>, Ann <ann@x.example> undefined' => nil }.each do |cell, card|
      ['juha@x.example', card].compact.each do |known|
        assert_equal [card].compact, mail_from('juha@x.example', known).from_header(cell).cards.values, cell
      end
    end
    # Without knowing the name, it can be Ann's.
    assert_empty mail_from('juha@x.example').from_header('juha@x.example, Ann <ann@x.example> Juha Salo').cards
    assert_equal 'Juha <juha@x.example>',
                 mail_from('juha@x.example').from_header('Juha <juha@x.example> Juha Salo').text
  end

  it 'tells whose name in the address book it is' do
    three = nameless('a@x.example', 'b@x.example', 'c@x.example')
    cards = ->(people, names) { mail_to(people).to_header("a@x.example, b@x.example, c@x.example #{names}").cards }
    known = { **three, 'a@x.example' => 'Ann', 'c@x.example' => 'Lee, Cid' }
    assert_equal({ 'a@x.example' => 'Ann', 'c@x.example' => 'Lee, Cid' }, cards[known, 'Ann undefined Lee, Cid'])
    three.each_key.with_index do |address, i|
      names = %w[undefined undefined undefined].tap { _1[i] = 'Bob Lee' }
      assert_equal({ address => 'Bob Lee' }, cards[three, names.join(' ')])
    end
    assert_empty cards[three, 'undefined undefined undefined']
    assert_empty cards[known, 'Ann Bob Lee undefined'] # of Ann, it could be a part
    assert_equal({ 'c@x.example' => 'Lee, Cid' }, cards[known, 'Ann Bob Lee Lee, Cid'])
    assert_empty mail_to(three).to_header('a@x.example, b@x.example, c@x.example, T: ; undefined undefined Bob').cards
  end

  it 'reads a hostile header of any length at once' do
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    ['@', ':', ',', '<', '< ', ', ', ':a', '"', '(', ' ', 'x', 'x (', ' undefined', "'a@x.example", 'a@x.example ',
     'a@x.example (', 'a@x.example <'].each do |text|
      people = mail_to(nameless('a@x.example', 'x', 'b@x.example'))
      people.to_header("#{text * 60_000}@")
      people.to_header("#{text * 60_000} undefined undefined undefined")
      mail_from('a@x.example').from_header(text * 60_000)
    end
    all = Array.new(60_000) { "a#{_1}@x.example" }
    people = mail_to(nameless(*all))
    to = all.join(', ')
    assert_equal to, people.to_header(to + (' undefined' * all.size)).text
    # Too many to look for each, so the names stay.
    assert_operator people.to_header("#{to}#{' undefined' * (all.size - 1)} Later").text, :start_with?, to
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 5
  end

  it 'reads the people of each mail from the index' do
    Dir.mktmpdir do |dir|
      fake = ThunderbirdDesktop::Testing::FakeProfile.new(File.join(dir, 'profile'))
      me = ThunderbirdDesktop::Testing::FakeProfile::USER
      fake.mail(from: 'Mira <Mira@lumo.example>', to: [me, 'bob@x.example'],
                cc: ['mira@lumo.example', 'Ann <ann@x.example>'], subject: 'a')
      gloda = ThunderbirdDesktop::Gloda.new(gloda_path: fake.profile.gloda_path, cache_dir: File.join(dir, 'cache'))
      people = gloda.with_fresh_db { |db| described_class.of(db, [1]) }
      assert_equal %w[mira@lumo.example Mira], people[1].author.to_h.values
      assert_equal %w[me@example.com bob@x.example], people[1].to.map(&:address)
      assert_equal %w[me@example.com bob@x.example ann@x.example], people[1].added.map(&:address)
      assert_equal [nil, [], []], people[2].to_h.values
    ensure
      gloda&.close
    end
  end
end
