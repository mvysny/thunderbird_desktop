# frozen_string_literal: true

require 'tmpdir'

describe ThunderbirdDesktop::Drafts do
  # Yields the drafts, what was launched, and the profile folder.
  def with_drafts
    Dir.mktmpdir do |dir|
      launched = []
      launcher = Object.new
      launcher.define_singleton_method(:launch) { |arg| launched << arg }
      drafts = described_class.new(profile: ThunderbirdDesktop::Profile.new(dir:, variant: :apt), outbox: 'my-outbox',
                                   launcher:)
      yield drafts, launched, dir
    end
  end

  it 'opens a new mail without writing a file' do
    with_drafts do |drafts, launched, dir|
      drafts.mail(to: ['a@x.example'], bcc: ['b@x.example'], subject: 'Hi & bye')
      drafts.mail
      assert_equal ['mailto:a@x.example?bcc=b@x.example&subject=Hi%20%26%20bye', 'mailto:'], launched
      assert_empty Dir.children(dir)
    end
  end

  it 'stages a reply and an event in its folder, until it is closed' do
    with_drafts do |drafts, launched, dir|
      from = ThunderbirdDesktop::Accounts::Identity.new(email: 'me@x.example', name: 'Me')
      drafts.reply(from:, to: ['a@x.example'], subject: 'Re: Hi', thread: ['1@x.example'], body: 'Yes.')
      drafts.event(title: 'Planning', start: Time.utc(2026, 11, 26, 10))

      assert_equal [File.join(dir, 'my-outbox')], launched.map { File.dirname(_1) }.uniq
      assert_equal(%w[.eml .ics], launched.map { File.extname(_1) })
      reply = Mail.new(File.binread(launched.first))
      assert_equal [['me@x.example'], ['a@x.example'], '1@x.example', 'Yes.'],
                   [reply.from, reply.to, reply.in_reply_to, reply.body.decoded]
      assert_includes File.read(launched.last), "SUMMARY:Planning\r\nEND:VEVENT"

      drafts.close
      assert_empty(launched.select { File.exist?(_1) })
    end
  end

  it "raises an error of its own when a draft can't be written, and opens nothing" do
    with_drafts do |drafts, launched, dir|
      File.write(File.join(dir, 'my-outbox'), 'a file in its place')
      [-> { drafts.reply(from: nil, to: [], subject: 'Re: Hi', thread: [], body: 'Yes.') },
       -> { drafts.event(title: 'Planning', start: Time.utc(2026, 11, 26, 10)) }].each do |draft|
        assert_match(/couldn't write the draft/, assert_raises(ThunderbirdDesktop::Outbox::Error, &draft).message)
      end
      assert_empty launched
    end
  end
end
