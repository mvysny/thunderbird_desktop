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

  # @param id [String]
  # @param entity [String] the body, with its own headers before it.
  # @return [String]
  def shape(id, entity) = <<~EML
    From: Nadia Brandt <nadia@brandt.example>
    To: Alex Novak <alex@novak.example>
    Subject: Of #{id}
    Message-ID: <#{id}@brandt.example>
    Date: Tue, 08 Dec 2026 09:00:00 +0200
    MIME-Version: 1.0
    #{entity}
  EML

  # @param id [String]
  # @param eml [String] the mail it forwards, as an attachment.
  # @param name [String, nil] its file name.
  # @return [String]
  def forward(id, eml, name: nil) = shape(id, <<~MIME)
    Content-Type: multipart/mixed; boundary="#{id}"

    --#{id}
    Content-Type: text/plain; charset=UTF-8

    This is #{id}.
    --#{id}
    Content-Type: message/rfc822
    Content-Disposition: attachment#{"; filename=\"#{name}\"" if name}

    #{eml}
    --#{id}--
  MIME

  # @param id [String]
  # @param lines [Array<String>]
  # @param type [String]
  # @return [String]
  def long(id, lines, type: 'text/plain')
    shape(id, "Content-Type: #{type}; charset=UTF-8\nContent-Transfer-Encoding: 8bit\n\n#{lines.join("\n")}")
  end

  # @return [Array<String>] mails as other programs build them, each also forwarded, and long ones.
  def shapes
    names = { claim: 'claim-outlook', quote: 'quote-apple-mail', statement: 'statement-odd-leaves',
              offer: 'offer-related', minutes: 'minutes-empty-parts', budget: 'budget-appledouble' }
    originals = names.transform_values { mail(_1).first }
    forwards = originals.to_h { |id, eml| [id, forward("fwd-#{id}", eml)] }
    fwd_lunch = forward('fwd-lunch', mail('lunch').first, name: '')
    rules = (1..900).map { "#{_1}. Schodište ostáva voľné." } + ['The last one is about marmalade.']
    [*originals.values, *forwards.values, forward('fwd-fwd-claim', forwards[:claim], name: 'correspondence.eml'),
     fwd_lunch, forward('fwd-fwd-lunch', fwd_lunch), forward('fwd-reply', mail('lunch-reply').first),
     long('long', rules), long('whole', rules.last(650)), long('html', rules.map { "<p>#{_1}</p>" }, type: 'text/html'),
     long('emoji', ['🙂' * 10] * 1100), long('even', ['x' * 39] * 600)]
  end

  # Opens each attachment listed, by its number.
  #
  # @param id [String]
  # @param forward [String, nil] the number of the forwarded mail to look into.
  # @return [Array<Array(String, String, String)>] name, type, content.
  def attachments(id, forward: nil)
    listed = if forward
               ThunderbirdDesktop::ForwardedMail.parse(@reader.mail.attachment(id, forward).bytes).attachments
             else
               @reader.mail.read(id).attachments
             end
    listed.each_with_index.map do |attachment, i|
      [attachment.name, attachment.content_type, @reader.mail.attachment(id, [*forward, i + 1].join('.')).bytes]
    end
  end

  before(:context) do
    @home = Dir.mktmpdir('thunderbird-live-')
    account = Testbed::Account.new(
      address: 'alex@novak.example', name: 'Alex Novak',
      folders: { 'INBOX' => mail('invoice', 'lunch', 'lunch-reply', 'stranger-1', 'stranger-2'),
                 'Sent' => mail('kiln-day', 'kiln-rules'), 'Kôš' => mail('kettle-tips'),
                 'Junk' => mail('kettle-prize'), 'Shapes' => shapes, 'Insurance' => mail('claim-outlook') },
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
    assert_equal [:on, :present, 29], [health.search_setting, health.index, health.messages]
    assert_equal 29, @reader.mail.stats.downloaded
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

  # The list of a forwarded mail is the gem's, and that of the same mail in a folder is Gloda's.
  it "lists no image that Outlook's HTML shows, but one beside it, in a forward too" do
    expected = [['claim-form.pdf', 'application/pdf', "%PDF-1.4\nclaim form\n"],
                ['image002.png', 'image/png', "\x89PNG\r\n\x1A\nstamp".b],
                ['winmail.dat', 'application/ms-tnef',
                 ['789f3e220100010690080004000000000001000100010790060008000000e404000000000000e800'].pack('H*')]]
    assert_equal expected, attachments('claim@revontuli.example')
    assert_equal expected, attachments('fwd-claim@brandt.example', forward: '1')
  end

  it 'lists the PDF that Apple Mail puts inside the HTML alternative, in a forward too' do
    expected = [['lakeside-quote.pdf', 'application/pdf', "%PDF-1.4\nlakeside quote\n"]]
    assert_equal expected, attachments('quote@cabins.example')
    assert_equal expected, attachments('fwd-quote@brandt.example', forward: '1')
  end

  it 'lists a part without a name by its path, but a text one only if marked as an attachment, in a forward too' do
    expected = [['Part 1.2', 'text/plain', 'Account summary: invoice 5120 is open.'],
                ['statement.csv', 'text/csv', "invoice,total,due\n5120,84.50,2026-12-21"],
                ['notes.txt', 'text/plain', 'Notes from accounts: no late fee this month.'],
                ['Part 1.5', 'application/octet-stream', "\x00STATEMENT\xFF".b]]
    assert_equal expected, attachments('statement@paper.example')
    assert_equal expected, attachments('fwd-statement@brandt.example', forward: '1')
    # The other one is the end of the body.
    body = @reader.mail.read('statement@paper.example').body
    assert_match(/\ADear Alex.*Billing--\nPaper & Co\..*Do not reply\.\z/m, body)
    refute_includes body, 'Account summary'
  end

  it 'lists what is beside an HTML, a PDF or an image that it does not show, in a forward too' do
    expected = [['terrace.png', 'image/png', "\x89PNG\r\n\x1A\nterrace".b],
                ['offer.pdf', 'application/pdf', "%PDF-1.4\noffer\n"]]
    assert_equal expected, attachments('offer@olsen.example')
    assert_equal expected, attachments('fwd-offer@brandt.example', forward: '1')
  end

  # Its boundary isn't ASCII either.
  it 'counts an empty part, unless no empty line ends its headers, so that a number opens the right one' do
    expected = [['minutes.pdf', 'application/pdf', "%PDF-1.4\nminutes\n"],
                ['Part 1.4', 'application/octet-stream', "\x00MINUTES\xFF".b],
                ['plan.png', 'image/png', "\x89PNG\r\n\x1A\nplan".b]]
    assert_equal expected, attachments('minutes@horak.example')
    assert_equal expected, attachments('fwd-minutes@brandt.example', forward: '1')
  end

  # The Mac's resource fork comes first; Thunderbird lists the two as one, unless a part is missing.
  it 'opens the file itself of a multipart/appledouble, in a forward too' do
    expected = [['budget.xls', 'multipart/appledouble', "BUDGET\x00\xFF".b],
                ['plan.doc', 'application/msword', "PLAN\x00\xFF".b],
                ['lone.pdf', 'application/pdf', 'LONE'],
                ['map.pdf', 'application/pdf', 'MAP']]
    assert_equal expected, attachments('budget@dorn.example')
    assert_equal expected, attachments('fwd-budget@brandt.example', forward: '1')
  end

  it 'takes the text of a mail without a Content-Type for its body, in a forward too' do
    message = @reader.mail.read('lunch-2@inbox.example')
    assert_equal ['Count me in.', []], [message.body, message.attachments]
    forward = ThunderbirdDesktop::ForwardedMail.parse(@reader.mail.attachment('fwd-reply@brandt.example', '1').bytes)
    assert_equal [['Count me in.'], []], [forward.body_parts.map { _1.decoded.strip }, forward.attachments]
  end

  it 'names a forward without a file name by its subject if its Content-Type has a charset, in a forward too' do
    listed = attachments('fwd-lunch@brandt.example')
    assert_equal([['Lunch on Friday.eml', 'message/rfc822']], listed.map { _1.first(2) })
    assert_equal listed, attachments('fwd-fwd-lunch@brandt.example', forward: '1')
  end

  it 'lists of a forwarded forward only the outer one, which has the inner, whose attachments open by number' do
    id = 'fwd-fwd-claim@brandt.example'
    assert_equal([%w[correspondence.eml message/rfc822]], attachments(id).map { _1.first(2) })
    # A forward without a file name, nor a charset for the whole of it.
    inner = attachments('fwd-claim@brandt.example')
    assert_equal([%w[ForwardedMessage.eml message/rfc822]], inner.map { _1.first(2) })
    assert_equal inner, attachments(id, forward: '1')
    assert_equal attachments('claim@revontuli.example'), attachments(id, forward: '1.1')
  end

  it 'finds a mail by the text and the attachments of a forward in it, at any depth, but not by the name of that' do
    ids = %w[claim@revontuli.example fwd-claim@brandt.example fwd-fwd-claim@brandt.example]
    %w[policyholder winmail].each do |word|
      assert_equal ids, @reader.mail.search(query: word, limit: 9).hits.map(&:id).sort, word
    end
    assert_empty @reader.mail.search(query: 'correspondence', limit: 9).hits
    # Without anything in between.
    claim = @reader.mail.read(ids.first).body
    assert_equal "This is fwd-fwd-claim.This is fwd-claim.#{claim}", @reader.mail.read(ids.last).body
  end

  it 'has the first 20 K characters of a long body, up to the end of a line, and tells that more is missing' do
    cap = ThunderbirdDesktop::Gloda::PART_CAP
    message = @reader.mail.read('long@brandt.example')
    assert_includes cap..(cap + 40), message.body.length
    assert message.body.end_with?('Schodište ostáva voľné.')
    assert message.cut?
    # Its last line, which only the shorter one has.
    assert_equal ['whole@brandt.example'], @reader.mail.search(query: 'marmalade', limit: 5).hits.map(&:id)
    # An emoji counts as two.
    message = @reader.mail.read('emoji@brandt.example')
    assert_includes (cap / 2)..(cap / 2 + 600), message.body.length
    assert message.cut?
    # Cut after a newline, which Gloda drops.
    message = @reader.mail.read('even@brandt.example')
    assert_equal cap - 1, message.body.length
    assert message.cut?
  end

  it 'has all of a body with fewer characters, however many bytes they are' do
    message = @reader.mail.read('whole@brandt.example')
    assert_operator message.body.bytesize, :>, ThunderbirdDesktop::Gloda::PART_CAP
    assert message.body.end_with?('marmalade.')
    refute message.cut?
  end

  it 'has less text of a long HTML mail, whose markup counts too, and cannot tell that it is cut' do
    message = @reader.mail.read('html@brandt.example')
    assert_includes 1000...ThunderbirdDesktop::Gloda::PART_CAP, message.body.length
    refute message.body.include?('marmalade') || message.cut?
  end

  it 'finds a mail in two folders once, in the folder asked for, and names both' do
    id = 'claim@revontuli.example'
    [nil, 'Insurance', 'Shapes'].each do |folder|
      hits = @reader.mail.search(subject: 'water damage', folder:, limit: 5).hits
      assert_equal [id], hits.map(&:id), folder
      assert_equal folder, hits.first.folder if folder
    end
    paths = @reader.mail.read(id).folder_uris.map { ThunderbirdDesktop::MailFolder.path_of(_1) }
    assert_equal %w[Insurance Shapes], paths.sort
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
