# frozen_string_literal: true

require 'tmpdir'

describe ThunderbirdDesktop::Testing::FakeDrafts do
  def drafts = @drafts ||= described_class.new

  def identity = ThunderbirdDesktop::Accounts::Identity.new(email: 'me@example.com', name: 'Me')

  def reply
    ThunderbirdDesktop::Reply.new(from: identity, to: ['a@x.example'], cc: ['c@x.example'], skipped: [],
                                  subject: 'Re: Hi', thread: ['1@x.example'], author: 'A', own: false)
  end

  it 'takes every call Drafts does' do
    real = ThunderbirdDesktop::Drafts
    calls = described_class.public_instance_methods(false) - [:opened]
    assert_equal real.public_instance_methods(false).sort, calls.sort
    real.public_instance_methods(false).each do |name|
      assert_equal real.instance_method(name).parameters, described_class.instance_method(name).parameters, name
    end
  end

  it 'keeps what would have opened, in order' do
    start = Time.utc(2026, 11, 26, 10)
    drafts.mail(to: ['a@x.example'], subject: 'Hi')
    drafts.reply(reply, body: 'Yes.', cc: [])
    drafts.event(title: 'Planning', start:, location: 'Room 2')
    drafts.close
    assert_equal [
      described_class::OpenedMail.new(to: ['a@x.example'], cc: [], bcc: [], subject: 'Hi', body: nil),
      described_class::OpenedReply.new(from: identity, to: ['a@x.example'], cc: [], subject: 'Re: Hi',
                                       thread: ['1@x.example'], body: 'Yes.'),
      described_class::OpenedEvent.new(title: 'Planning', start:, finish: nil, all_day: false, location: 'Room 2',
                                       description: nil)
    ], drafts.opened
  end

  it 'refuses what Drafts would, and keeps none of it' do
    [-> { drafts.mail(to: 'a@x.example') }, -> { drafts.reply(reply, body: nil) },
     -> { drafts.event(title: 'Planning', start: '10:00') }].each { |call| assert_raises(NoMethodError, &call) }
    ['Mira <mira@lumo.example>', 'a@x.example, eve@y.example'].each do |to|
      [-> { drafts.mail(to: [to]) }, -> { drafts.reply(reply, body: 'Yes.', to: [to]) }].each do |call|
        assert_raises(ThunderbirdDesktop::InvalidAddress, &call)
      end
    end
    assert_empty drafts.opened
  end

  it 'answers a mail of a FakeProfile' do
    Dir.mktmpdir do |dir|
      id = nil
      profile = ThunderbirdDesktop::Testing::FakeProfile.create(File.join(dir, 'profile')) do |fake|
        id = fake.mail(from: 'Mira <mira@lumo.example>', subject: 'Plans')
      end
      reader = ThunderbirdDesktop.open(profile:, cache_dir: File.join(dir, 'cache'))
      drafts.reply(reader.mail.reply_to(id), body: 'Yes.')
      opened = drafts.opened.first
      assert_equal [['mira@lumo.example'], 'Re: Plans', [id]], [opened.to, opened.subject, opened.thread]
    ensure
      reader&.close
    end
  end

  # What the class doc says to test a missing Thunderbird with.
  it 'has a real counterpart for a computer without Thunderbird' do
    Dir.mktmpdir do |dir|
      launcher = ThunderbirdDesktop::Launcher.new(thunderbird_bin: 'no-such-program')
      real = ThunderbirdDesktop::Drafts.new(profile: ThunderbirdDesktop::Profile.new(dir:, variant: :override),
                                            outbox: 'test', launcher:)
      assert_raises(ThunderbirdDesktop::Launcher::Error) { real.mail(to: ['a@x.example']) }
    end
  end
end
