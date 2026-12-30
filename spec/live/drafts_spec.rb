# frozen_string_literal: true

require_relative 'live_helper'

# What Thunderbird shows for each draft, opened as a program that uses this gem
# opens it. A file it may not read is no error to Thunderbird, so only the
# window's content tells.
describe ThunderbirdDesktop::Drafts do
  include LiveThunderbird

  # @return [Hash{String => Object}, nil] the compose window, once it is filled in.
  def compose_window(profile, subject)
    windows(profile).find { _1['type'] == 'msgcompose' && _1['subject'] == subject && !_1['body'].to_s.empty? }
  end

  # @return [String, nil] the text of the calendar import's tab, once there is one.
  def import_tab(profile)
    windows(profile).flat_map { _1['tabs'].to_a }.find { _1['url'] == 'about:import#calendar' }&.fetch('text')
  end

  it 'opens a mail, a reply and an event' do
    profile = profile_with_account
    drafts = described_class.new(profile:, outbox: 'my-app-outbox', launcher:)

    drafts.mail(to: ['a@x.example'], bcc: ['b@x.example'], subject: 'Hi & bye', body: "One\nTwo")
    mail = wait_for('mail') { compose_window(profile, 'Hi & bye') }
    assert_equal ['a@x.example', 'b@x.example', "One\nTwo"], [mail['to'], mail['bcc'], mail['body'].strip]
    stop

    from = ThunderbirdDesktop::Accounts::Identity.new(email: 'me@x.example', name: 'Me')
    original = ThunderbirdDesktop::Reply.new(from:, to: ['a@x.example'], cc: [], subject: 'Re: Hi',
                                             thread: ['1@x.example'], author: 'A', own: false)
    drafts.reply(original, body: 'Yes, Žofia.')
    reply = wait_for('reply') { compose_window(profile, 'Re: Hi') }
    assert_equal ['a@x.example', '<1@x.example>', 'Yes, Žofia.'],
                 [reply['to'], reply['references'], reply['body'].strip]
    stop

    drafts.event(title: 'Planning', start: Time.new(2027, 1, 5, 10))
    wait_for('event') { import_tab(profile)&.include?('Planning') }
  end
end
