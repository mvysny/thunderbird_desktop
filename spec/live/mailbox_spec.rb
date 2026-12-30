# frozen_string_literal: true

require 'tmpdir'
require_relative 'live_helper'
require_relative '../../dev/testbed'

# Mail that this machine's own Thunderbird downloaded and indexed, and events it
# stored, read while it still runs. The mail is in mail/*.eml, the events in
# calendars/*.ics.
#
# Not on a snap, which has a /tmp of its own and so can't open the profile there.
describe 'a mailbox the installed Thunderbird wrote',
         skip: LiveThunderbird::SNAP && "a snap can't open a profile in /tmp" do
  # @return [Hash{Symbol => Object}] what {Testbed.start} needs for a Flatpak.
  def confinement
    flatpak = LiveThunderbird::FLATPAK or return {}

    { command: flatpak.command, env: flatpak.env, profile_dir: "#{flatpak.dir(@home)}/profile" }
  end

  # @param names [Array<String>]
  # @return [Array<String>]
  def mail(*names) = names.map { File.binread("#{__dir__}/mail/#{_1}.eml") }

  # @param name [String]
  # @return [String]
  def calendar(name) = File.read("#{__dir__}/calendars/#{name}.ics", encoding: 'UTF-8')

  # @param name [String]
  # @return [Array<Array>] the account's folders of that name, without Local Folders' own.
  def folders(name)
    @reader.mail.folders.select { _1.named?(name) && _1.account == 'alex@novak.example' }
           .map { [_1.path, _1.role, _1.messages, _1.searched] }
  end

  # @param query [String]
  # @return [Array<Array>] the contacts found: address, name, how many mails, and how many the user sent.
  def people(query)
    @reader.contacts.search(query:, limit: 5).hits.map { [_1.address, _1.name, _1.count, _1.sent] }
  end

  before(:context) do
    @home = Dir.mktmpdir('thunderbird-live-')
    account = Testbed::Account.new(
      address: 'alex@novak.example', name: 'Alex Novak',
      folders: { 'INBOX' => mail('invoice', 'lunch', 'lunch-reply', 'stranger-1', 'stranger-2'),
                 'Sent' => mail('kiln-day', 'kiln-rules'), 'Kôš' => mail('kettle-tips'),
                 'Junk' => mail('kettle-prize') },
      special_use: { 'Sent' => '\Sent', 'Kôš' => '\Trash', 'Junk' => '\Junk' }
    )
    subscribed = [Testbed::NetworkCalendar.new(name: 'Work', ics: calendar('work'), offline: true),
                  Testbed::NetworkCalendar.new(name: 'Family', ics: calendar('family'), offline: false)]
    # Of a mail's first recipient, a Bcc one, and an author whose mail has no name.
    cards = { 'mira@lumo-studio.example' => 'Mira Koskinen', 'pia@lind.example' => 'pia@old.example',
              'juha.salo@inbox.example' => 'Juha Salo' }
    @testbed = Testbed.start(home: @home, account:, cards:, calendar: calendar('home'), network_calendars: subscribed,
                             **confinement)
    profile = ThunderbirdDesktop::Profile.discover(profile_dir: @testbed.profile_dir)
    @reader = ThunderbirdDesktop.open(profile:, cache_dir: "#{@home}/snapshot")
  end

  after(:context) do
    @reader&.close
    @testbed&.stop
    FileUtils.rm_rf(@home)
  end

  it 'has every message in its index, and its search on' do
    health = @reader.health
    puts "Thunderbird #{health.thunderbird_version}, Gloda schema #{health.schemas[:mail]}, #{health.messages} messages"
    assert_equal [:on, :present, 7], [health.search_setting, health.index, health.messages]
    assert_equal 7, @reader.mail.stats.downloaded
    assert health.profile.mail_account?
  end

  it 'finds a message by its text' do
    hits = @reader.mail.search(query: 'kettle', limit: 5).hits
    assert_equal ['invoice-4471@kettle.example'], hits.map(&:id)
    hit = hits.first
    assert_equal 'Invoice 4471 – November', hit.subject
    assert_equal 'Petra Nováková <billing@kettle.example>', hit.from
    assert_equal 'Alex Novak <alex@novak.example>', hit.to
    assert_equal Time.utc(2026, 11, 30, 8, 15), hit.date
    assert_equal 'INBOX', hit.folder
  end

  it 'reads a message and its attachment' do
    message = @reader.mail.read('invoice-4471@kettle.example')
    assert_includes message.body, 'Dobrý deň, the invoice for the kettle is attached.'
    listed = message.attachments.map { [_1.name, _1.content_type] }
    assert_equal [['invoice-4471.pdf', 'application/pdf']], listed
    # From the message's stored copy, as Gloda keeps no attachment.
    assert_equal "%PDF-1.7\n%\xE2\xE3\xCF\xD3\n".b, @reader.mail.attachment(message.id, '1').bytes
  end

  it "finds a thread's reply under the subject without its Re:" do
    hits = @reader.mail.search(subject: 'lunch on friday', limit: 5).hits
    assert_equal %w[lunch-2@inbox.example lunch-1@lumo-studio.example], hits.map(&:id)
    assert_equal ['Lunch on Friday'], hits.map(&:subject).uniq
  end

  it 'finds nothing in Trash or Junk, and says so of Trash, whatever the server calls it' do
    # 153.7.0 names a Trash like Kôš in prefs.js only at its next folder discovery: design/thunderbird.md.
    version = @reader.health.thunderbird_version
    skip "Thunderbird #{version} doesn't name this Trash yet" if Gem::Version.new(version) < Gem::Version.new('153.9')

    page = @reader.mail.search(query: 'kettle', limit: 5)
    assert_equal [['invoice-4471@kettle.example'], ['alex@novak.example']], [page.hits.map(&:id), page.unsearched_trash]
    assert_equal [['Kôš', :trash, 0, false]], folders('trash')
    assert_equal [['Junk', nil, 0, false]], folders('junk')
    %w[trash Kôš junk].each do |name|
      assert_raises(ThunderbirdDesktop::FolderNotIndexed, name) { @reader.mail.search(folder: name, limit: 5) }
    end
  end

  it 'tells the people a mail went to, and nothing that Gloda adds' do
    hit = @reader.mail.search(subject: 'kiln day', limit: 5).hits.first
    assert_equal '"Koskinen, Mira" <mira@lumo-studio.example>, Virtánen, Jana <jana@pottery.example>, ' \
                 "tomas@garden.example, sean.o'brien@acme.example", hit.to
    assert_equal hit.to, @reader.mail.read(hit.id).to
    # Ilse is in its Cc, Noor and Pia in its Bcc.
    %w[jana ilse noor@haddad].each do |to|
      assert_equal [hit.id], @reader.mail.search(to:, limit: 5).hits.map(&:id), to
    end
    # To nobody but a Bcc.
    assert_equal 'undisclosed-recipients: ;', @reader.mail.search(subject: 'kiln rules', limit: 5).hits.first.to
  end

  it "finds a person's address, and puts whom the user wrote to before a stranger of the same name" do
    # The stranger wrote twice, and the user to Jana once.
    assert_equal [['jana@pottery.example', 'Virtánen, Jana', 1, 1],
                  ['jana.virtanen@prizes.example', 'Jana Virtánen', 2, 0]], people('jana virtanen')
    # An author, a recipient, "Koskinen, Mira" beside others, and in a Bcc.
    assert_equal [['mira@lumo-studio.example', 'Mira Koskinen', 4, 2]], people('koskinen')
    # An address without a name, and the last one, with an apostrophe.
    assert_equal [['tomas@garden.example', nil, 1, 1]], people('tomas')
    assert_equal [["sean.o'brien@acme.example", nil, 1, 1]], people('brien')
    # In a Cc and a Bcc.
    assert_equal [['ilse@berg.example', 'Ilse Berg', 1, 1]], people('ilse')
    assert_equal [['noor@haddad.example', 'Noor Haddad', 1, 1]], people('noor')
    # Her card has an old address for a name, to which no mail went.
    assert_equal [['pia@lind.example', 'pia@old.example', 2, 2]], people('pia')
  end

  it 'gives the name on a card to the author alone, as it can be any recipient\'s' do
    assert_equal [['juha.salo@inbox.example', 'Juha Salo', 1, 0]], people('juha')
    hit = @reader.mail.search(subject: 'lunch on friday', from: 'juha salo', limit: 5).hits.first
    assert_equal ['juha.salo@inbox.example Juha Salo', 'Mira Koskinen <mira@lumo-studio.example>'], [hit.from, hit.to]
  end

  it 'tells the domains the user has sent mail to from those that only wrote' do
    domains = %w[prizes.example garden.example lumo-studio.example kettle.example berg.example haddad.example
                 old.example]
    assert_equal %w[garden.example lumo-studio.example berg.example haddad.example],
                 @reader.contacts.domains_sent_to(domains)
  end

  it 'finds and reads an event, its guests included' do
    page = @reader.calendar.search(query: 'kosice', limit: 5)
    assert_equal 1, page.hits.size
    # In a local calendar, as Thunderbird names the one it makes in English.
    event = @reader.calendar.read(page.hits.first.id)
    assert_equal ['Home', 'Dentist, check-up', 'CONFIRMED'], [event.calendar, event.title, event.status]
    assert_equal [Time.utc(2026, 12, 3, 13), Time.utc(2026, 12, 3, 13, 45)], [event.start, event.finish]
    assert_equal ['Europe/Bratislava'] * 2, [event.start_tz, event.finish_tz]
    assert_equal ['Zubná ambulancia, Košice', "Bring the insurance card;\nask about the X-ray."],
                 [event.location, event.description]
    refute event.all_day? || event.recurring?
    guests = event.attendees.map { [_1.name, _1.email, _1.status, _1.organizer?] }
    assert_equal [['Nováková, Petra', 'petra@dentist.example', nil, true],
                  ['Alex Novak', 'alex@novak.example', 'ACCEPTED', false]], guests
  end

  it 'finds a whole-day event on its last day, and not on the day after' do
    on = lambda do |day|
      @reader.calendar.search(after: Time.local(2026, 12, day), before: Time.local(2026, 12, day, 23), limit: 5).hits
    end
    assert_empty on[9]
    hit = on[8].first
    assert_equal ['Team offsite', true, 'floating'], [hit.title, hit.all_day?, hit.start_tz]
    assert_equal [Time.utc(2026, 12, 7), Time.utc(2026, 12, 9)], [hit.start, hit.finish]
  end

  it 'lists a series at its local time, but for the occurrence that was deleted and the one that was moved' do
    hits = @reader.calendar.search(query: 'standup', after: Time.utc(2026, 10, 1), limit: 9).hits
    # At 9:00 in Bratislava, where the clocks went back on 25 October.
    assert_equal [Time.utc(2026, 10, 19, 7), Time.utc(2026, 10, 26, 8), Time.utc(2026, 11, 2, 10),
                  Time.utc(2026, 11, 16, 8)], hits.map(&:start)
    assert hits.all?(&:recurring?)
    # The moved one has no room, and doesn't take the series'.
    events = hits.map { @reader.calendar.read(_1.id) }
    assert_equal ['Room 4', 'Room 4', nil, 'Room 4'], events.map(&:location)
    assert_equal ['Standup with the customer', Time.utc(2026, 11, 2, 10), Time.utc(2026, 11, 2, 10, 30)],
                 [events[2].title, events[2].start, events[2].finish]

    # Without a range it is one hit, at its last date once it is over.
    hits = @reader.calendar.search(query: 'standup', limit: 9, now: Time.utc(2026, 12, 1)).hits
    assert_equal [Time.utc(2026, 11, 16, 8)], hits.map(&:start)
  end

  # Its flags are a series' alone; the edited one above has more.
  it 'lists a whole-day series that nobody edited' do
    hits = @reader.calendar.search(query: 'rent', after: Time.local(2026, 10, 1), limit: 9).hits
    assert_equal [10, 11, 12].map { Time.utc(2026, _1, 1) }, hits.map(&:start)
    assert(hits.all? { _1.recurring? && _1.all_day? })
  end

  it 'finds the events of a network calendar with Offline Support' do
    # At 14:00 in Outlook's name for the zone, which the feed defines itself. The third one was deleted.
    hits = @reader.calendar.search(query: 'budget', after: Time.utc(2026, 10, 1), limit: 5).hits
    assert_equal [Time.utc(2026, 10, 20, 12), Time.utc(2026, 10, 27, 13)], hits.map(&:start)
    assert_equal [%w[Work Teams] + ['Central Europe Standard Time']],
                 hits.map { |hit| [hit.calendar, hit.location, hit.start_tz] }.uniq

    # At 10:00 in Helsinki, but for the one moved by a day; the clocks went back on 25 October.
    hits = @reader.calendar.search(query: 'one-to-one', after: Time.utc(2026, 10, 1), limit: 9).hits
    assert_equal [Time.utc(2026, 10, 21, 7), Time.utc(2026, 10, 29, 11), Time.utc(2026, 11, 4, 8)], hits.map(&:start)
    assert_equal(hits.map(&:start), hits.map { @reader.calendar.read(_1.id).start })
  end

  it 'names a network calendar without Offline Support, whose events it cannot find' do
    page = @reader.calendar.search(query: 'birthday', limit: 5)
    assert_equal [[], [['Family', :not_stored]]], [page.hits, page.unsearched_calendars.map { [_1.name, _1.reason] }]
  end

  # Nested, as RSpec runs these after all of the above, whose mailbox they change.
  describe 'once its Trash is included in the search' do
    before(:context) { @testbed.include_in_search('Kôš') }

    it 'finds and reads the mail there, and still none in Junk' do
      page = @reader.mail.search(query: 'kettle', limit: 5)
      assert_equal %w[descaling@lumo-studio.example invoice-4471@kettle.example], page.hits.map(&:id).sort
      assert_empty page.unsearched_trash
      assert_equal [['Kôš', :trash, 1, true]], folders('trash')
      assert_equal [['Junk', nil, 0, false]], folders('junk')

      hit = @reader.mail.search(folder: 'trash', limit: 5).hits.first
      assert_equal ['descaling@lumo-studio.example', 'Kôš'], [hit.id, hit.folder]
      assert_includes @reader.mail.read(hit.id).body, 'Boil vinegar in the kettle'
    end
  end
end
