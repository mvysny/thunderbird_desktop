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
      # With a card that came later, a bit after the last address can be lost, but no address.
      later = people.to_header("#{to} undefined Mira Koskinen Later <b@old.example>").text
      next unless later # as for "bob lee"@x.example

      assert_operator to, :start_with?, later
      assert_includes(*[later, address].map { described_class.plain(_1) })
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

  it 'tells whose name in the address book it is, if Gloda has all of them' do
    header = 'a@x.example, b@x.example, c@x.example'
    people = mail_to({ 'a@x.example' => 'Ann', 'b@x.example' => 'b@x.example', 'c@x.example' => 'Lee, Cid' })
    { 'Ann undefined Lee, Cid' => { 'a@x.example' => 'Ann', 'c@x.example' => 'Lee, Cid' },
      'undefined undefined undefined' => {}, 'Ann Bob Lee, Cid' => {}, 'Ann Lee undefined Lee, Cid' => {} }
      .each do |names, cards|
        found = people.to_header("#{header} #{names}")
        assert_equal [header, cards], [found.text, found.cards], names
      end
  end

  it "tells the author's name in the address book" do
    { 'juha@x.example Juha Salo' => 'Juha Salo', 'Juha <juha@x.example> Salo, Juha' => 'Salo, Juha',
      'juha@x.example juha@old.example' => 'juha@old.example' }.each do |cell, card|
      found = mail_from('juha@x.example', card).from_header(cell)
      assert_equal [cell.delete_suffix(" #{card}"), [card]], [found.text, found.cards.values]
      # One that Gloda doesn't have can only be the author's too.
      assert_equal cell, mail_from('juha@x.example').from_header(cell).text
    end
    assert_equal 'juha@x.example', mail_from('juha@x.example').from_header('juha@x.example undefined').text
  end

  it 'reads a hostile header of any length at once' do
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    ['@', ':', ',', '<', '< ', ', ', ':a', '"', '(', ' ', 'x', 'x (', ' undefined', "a'", "'a@x.example",
     'a@x.example ', 'a@x.example (', 'a@x.example <'].each do |text|
      people = mail_to(nameless('a@x.example', 'x', 'b@x.example'))
      people.to_header("#{text * 60_000}@")
      people.to_header("#{text * 60_000} undefined undefined undefined")
      mail_from('a@x.example').from_header(text * 60_000)
    end
    all = Array.new(60_000) { "a#{_1}@x.example" }
    people = mail_to(nameless(*all))
    to = all.join(', ')
    assert_equal to, people.to_header(to + (' undefined' * all.size)).text
    assert_equal to, people.to_header("#{to}#{' undefined' * (all.size - 1)} Later").text
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 5
    assert Regexp.linear_time?(described_class.const_get(:ADDRESS))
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
