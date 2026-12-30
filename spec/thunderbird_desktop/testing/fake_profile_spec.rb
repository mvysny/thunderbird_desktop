# frozen_string_literal: true

require 'open3'
require 'tmpdir'

describe ThunderbirdDesktop::Testing::FakeProfile do
  # Yields the fake, and a reader open on it.
  def with_fake
    Dir.mktmpdir do |dir|
      fake = described_class.new(File.join(dir, 'profile'))
      reader = ThunderbirdDesktop.open(profile: fake.profile, cache_dir: File.join(dir, 'cache'))
      yield fake, reader
    ensure
      reader&.close
    end
  end

  def user = ThunderbirdDesktop::Accounts::Identity.new(email: 'me@example.com', name: 'Me')

  it 'starts as a set-up Thunderbird without mail' do
    with_fake do |fake, reader|
      health = reader.health
      assert_equal ['162.0', :on, :empty, 0, { mail: 30, calendar: 23 }],
                   [health.thunderbird_version, health.search_setting, health.index, health.events, health.schemas]
      assert_predicate fake.profile, :mail_account?
      assert_equal([['INBOX', :inbox, true], ['Sent', :sent, true], ['Trash', :trash, false]],
                   reader.mail.folders.map { [_1.path, _1.role, _1.searched] })
      assert_raises(ThunderbirdDesktop::EmptyIndex) { reader.mail.search(limit: 5) }
    end
  end

  it 'has its mail found and read, also what is added while the reader is open' do
    with_fake do |fake, reader|
      first = fake.mail(from: 'Mira Köskinen <mira@lumo.example>', subject: 'Re: Účet', body: 'The kettle.',
                        cc: ['jon@acme.example'])
      hit = reader.mail.search(query: 'kettle', limit: 5).hits.first
      assert_equal [first, 'Mira Köskinen <mira@lumo.example>', 'Me <me@example.com>', 'Účet',
                    'INBOX'],
                   [hit.id, hit.from, hit.to, hit.subject, hit.folder]
      assert_equal 'The kettle.', reader.mail.read(first).body

      second = fake.mail(from: 'jon@acme.example', subject: 'Lunch?')
      assert_equal [second, first], reader.mail.search(limit: 5).hits.map(&:id), 'newest first'
    end
  end

  it 'has attachments of any content, a forwarded mail among them' do
    with_fake do |fake, reader|
      pdf = "%PDF\n\xE2\xE3\0From - x\n--=_fake\n".b
      forward = "Subject: Terms\r\nContent-Type: text/plain; name=\"terms.txt\"\r\n\r\nNet 30."
      id = fake.mail(from: 'mira@lumo.example', subject: 'Files', body: "From - x\n--=_fake--\n",
                     attachments: { 'účet "1".pdf' => pdf, 'Fwd.eml' => forward, 'notes.txt' => 'café' })
      message = reader.mail.read(id)
      assert_equal "From - x\n--=_fake--\n", message.body
      assert_equal([['účet "1".pdf', 'application/pdf'], ['Fwd.eml', 'message/rfc822'], ['notes.txt', 'text/plain']],
                   message.attachments.map { [_1.name, _1.content_type] })
      assert_equal([pdf, forward, 'café', 'Net 30.'],
                   %w[1 2 3 2.1].map { reader.mail.attachment(id, _1).bytes })
      assert_equal [id], reader.mail.search(query: 'účet', limit: 5).hits.map(&:id)
    end
  end

  it 'has mail to reply to' do
    with_fake do |fake, reader|
      id = fake.mail(from: 'Mira <mira@lumo.example>', cc: ['jon@acme.example'], reply_to: 'office@lumo.example',
                     subject: 'Plans', references: ['plan-1@lumo.example'])
      reply = reader.mail.reply_to(id, all: true)
      assert_equal [user, ['office@lumo.example'], ['jon@acme.example'], 'Re: Plans', ['plan-1@lumo.example', id],
                    'Mira'],
                   [reply.from, reply.to, reply.cc, reply.subject, reply.thread, reply.author]
    end
  end

  it 'lists nothing of a mail that is not downloaded but its headers' do
    with_fake do |fake, reader|
      id = fake.mail(from: 'mira@lumo.example', subject: 'Big', body: 'x', attachments: { 'a.txt' => 'a' },
                     downloaded: false)
      message = reader.mail.read(id)
      assert_equal ['Big', '', [], false], [message.subject, message.body, message.attachments, message.downloaded?]
      assert_raises(ThunderbirdDesktop::NotDownloaded) { reader.mail.attachment(id, '1') }
    end
  end

  it 'keeps Trash out of the search until told' do
    with_fake do |fake, reader|
      fake.mail(from: 'mira@lumo.example', subject: 'Kept')
      gone = fake.mail(from: 'mira@lumo.example', subject: 'Gone', folder: 'Trash')
      page = reader.mail.search(limit: 5)
      assert_equal [['Kept'], ['me@example.com']], [page.hits.map(&:subject), page.unsearched_trash]
      assert_nil reader.mail.read(gone)

      fake.folder('Trash', searched: true)
      fake.mail(from: 'mira@lumo.example', subject: 'Gone too', folder: 'Trash')
      page = reader.mail.search(folder: 'trash', limit: 5)
      assert_equal [['Gone too'], []], [page.hits.map(&:subject), page.unsearched_trash]

      fake.folder('Inbox', searched: false)
      assert_raises(ThunderbirdDesktop::FolderNotIndexed) { reader.mail.search(folder: 'Inbox', limit: 5) }
    end
  end

  it 'has folders in folders, of any name' do
    with_fake do |fake, reader|
      ['Work/Účty & 100% [x]/2026', 'inbox/Sub', 'Účty'].each do |name|
        id = fake.mail(from: 'mira@lumo.example', subject: name, folder: name, attachments: { 'a.txt' => name })
        assert_equal [id], reader.mail.search(folder: name, limit: 5).hits.map(&:id), name
        assert_equal name, reader.mail.attachment(id, '1').bytes, "from the folder's own mbox"
      end
      assert_includes reader.mail.folders.map(&:path), 'Work/Účty & 100% [x]/2026'
    end
  end

  it 'finds one mail in two folders once' do
    with_fake do |fake, reader|
      %w[Inbox Work].each { fake.mail(from: 'mira@lumo.example', subject: 'Hi', id: 'same@x', folder: _1) }
      assert_equal ['same@x'], reader.mail.search(query: 'hi', limit: 5).hits.map(&:id)
      assert_equal 2, reader.mail.read('same@x').folder_uris.size
    end
  end

  it 'knows whom the user wrote to' do
    with_fake do |fake, reader|
      fake.mail(from: 'Eve <eve@phish.example>', subject: 'Hi')
      fake.mail(from: described_class::USER, to: ['Jon <jon@acme.example>'], subject: 'Hi', folder: 'Sent')
      assert_equal ['acme.example'], reader.contacts.domains_sent_to(%w[acme.example phish.example])
      jon = reader.contacts.search(query: 'jon', limit: 5).hits.first
      assert_equal ['jon@acme.example', 'Jon', 1], [jon.address, jon.name, jon.sent]
    end
  end

  it 'cuts a long body where Thunderbird does' do
    with_fake do |fake, reader|
      cap = ThunderbirdDesktop::Gloda::PART_CAP
      message = reader.mail.read(fake.mail(from: 'a@x.example', subject: 'Long', body: 'š' * (cap + 100)))
      assert_equal cap, message.body.length
      assert message.cut?
      # An emoji counts as two.
      message = reader.mail.read(fake.mail(from: 'a@x.example', subject: 'Emoji', body: 'š🙂' * cap))
      assert_equal 'š🙂' * (cap / 3), message.body[0, cap / 3 * 2]
      assert_operator message.body.length, :<, cap
      assert message.cut?
      # Fewer characters, but more bytes.
      whole = 'š' * (cap - 3)
      message = reader.mail.read(fake.mail(from: 'a@x.example', subject: 'Short', body: whole))
      assert_equal whole, message.body
      refute message.cut?
    end
  end

  it 'takes hostile values for data' do
    with_fake do |fake, reader|
      evil = "Hi\r\nBcc: evil@x.example\r\n\r\nFrom - x"
      id = fake.mail(from: 'mira@lumo.example', subject: evil, body: evil, attachments: { "a\r\nX: y.txt" => evil })
      assert_equal evil, reader.mail.attachment(id, '1').bytes
      assert_equal ['mira@lumo.example'], reader.mail.reply_to(id, all: true).to
      assert_empty reader.mail.reply_to(id, all: true).cc
    end
  end

  it 'has events: one-off, repeated and of whole days' do
    with_fake do |fake, reader|
      start = Time.utc(2026, 10, 21, 7)
      call = fake.event(title: 'Call', start:, location: 'Zoom', description: 'Budget',
                        attendees: ['jon@acme.example', 'Mira <mira@lumo.example>'])
      event = reader.calendar.read(call)
      assert_equal ['Call', start, start + 3600, 'Zoom', 'Budget', false, false],
                   [event.title, event.start, event.finish, event.location, event.description,
                    event.all_day?, event.recurring?]
      assert_equal([%w[jon@acme.example jon@acme.example], %w[Mira mira@lumo.example]],
                   event.attendees.map { [_1.name, _1.email] })

      # 10:00 in Helsinki on both sides of the clock change on October 25.
      fake.event(title: 'Standup', start:, repeats: 'FREQ=WEEKLY;COUNT=2', tz: 'Europe/Helsinki')
      assert_equal [start, Time.utc(2026, 10, 28, 8)],
                   reader.calendar.search(query: 'standup', after: Time.utc(2026), limit: 9).hits.map(&:start)

      fake.event(title: 'Offsite', start: Time.new(2026, 12, 1, 9), finish: Time.new(2026, 12, 2), all_day: true)
      days = reader.calendar.search(query: 'offsite', limit: 1).hits.first
      assert_equal [true, Time.utc(2026, 12, 1), Time.utc(2026, 12, 3)], [days.all_day?, days.start, days.finish]
    end
  end

  it 'has guests who replied, or not, and an organizer' do
    with_fake do |fake, reader|
      id = fake.event(title: 'Review', start: Time.utc(2026, 10, 21, 7), organizer: 'Ann Boss <ann@acme.example>',
                      attendees: ['"Vysny, Martin" <martin@example.com>',
                                  { address: 'jon@acme.example', status: 'TENTATIVE', role: 'OPT-PARTICIPANT' },
                                  { address: 'Room 3 <room3@acme.example>', status: nil, cutype: 'RESOURCE' }])
      guests = reader.calendar.read(id).attendees.map { _1.to_h.values }
      assert_equal [['Ann Boss', 'ann@acme.example', nil, nil, nil, true],
                    ['Vysny, Martin', 'martin@example.com', 'ACCEPTED', 'REQ-PARTICIPANT', nil, false],
                    ['jon@acme.example', 'jon@acme.example', 'TENTATIVE', 'OPT-PARTICIPANT', nil, false],
                    ['Room 3', 'room3@acme.example', nil, 'REQ-PARTICIPANT', 'RESOURCE', false]], guests
      assert_raises(ArgumentError) do
        fake.event(title: 'Typo', start: Time.utc(2026), attendees: [{ address: 'a@x.example', reply: 'DECLINED' }])
      end
    end
  end

  it 'makes a calendar that no search sees, for either reason' do
    with_fake do |fake, reader|
      fake.event(title: 'Standup', start: Time.utc(2026, 10, 21))
      search = lambda do
        page = reader.calendar.search(limit: 5)
        [page.hits.map(&:calendar), page.unsearched_calendars.map { [_1.name, _1.reason] }]
      end
      assert_equal [['Home'], []], search.call
      fake.unsearched_calendar('Family')
      fake.unsearched_calendar('Work', reason: :switched_off)
      fake.unsearched_calendar('Holidays', reason: :not_stored)
      seen = [['Family', :not_stored], ['Work', :switched_off], ['Holidays', :not_stored]]
      assert_equal [['Home'], seen], search.call
      # Thunderbird's own strings; the user's choice is a true without the quotes.
      switched_off = File.readlines(fake.profile.prefs_path, chomp: true).grep(/\.(disabled|auto-enabled)"/)
      assert_equal(['disabled", "true");', 'auto-enabled", "true");'], switched_off.map { _1.split('.').last })

      error = assert_raises(ArgumentError) { fake.unsearched_calendar('Typo', reason: :switched_of) }
      assert_includes error.message, ':switched_of'
      assert_equal [['Home'], seen], search.call
    end
  end

  it 'gives the profile it was told to make' do
    Dir.mktmpdir do |dir|
      profile = described_class.create(dir) { |fake| fake.mail(from: 'a@x.example', subject: 'Hi') }
      reader = ThunderbirdDesktop.open(profile:, cache_dir: File.join(dir, 'cache'))
      assert_equal 1, reader.health.messages
      reader.close
    end
  end

  it "isn't loaded with the gem" do
    script = 'require "thunderbird_desktop"; loaded = -> { $LOADED_FEATURES.grep(/fake_profile/).size }; ' \
             'before = loaded.call; ThunderbirdDesktop::Testing::FakeProfile; print before, loaded.call'
    out, status = Open3.capture2(RbConfig.ruby, '-I', File.expand_path('../../../lib', __dir__), '-e', script)
    assert_equal [true, '01'], [status.success?, out]
  end
end
