# frozen_string_literal: true

require 'tmpdir'
require 'fileutils'

# Over a synthetic profile: prefs.js with a work and a personal account, an
# mbox per account holding the originals' bytes, and a stand-in for Gloda's
# read, which supplies the subject and the folders.
describe ThunderbirdDesktop::Reply do
  def work = 'imap://me%40example.com@imap.example.com/INBOX'
  def personal = 'imap://me%40home.example@imap.example.com/INBOX'

  def prefs = <<~JS
    user_pref("mail.account.account1.identities", "id1");
    user_pref("mail.account.account1.server", "server1");
    user_pref("mail.account.account2.identities", "id2");
    user_pref("mail.account.account2.server", "server2");
    user_pref("mail.accountmanager.defaultaccount", "account1");
    user_pref("mail.identity.id1.fullName", "Me Myself");
    user_pref("mail.identity.id1.useremail", "me@example.com");
    user_pref("mail.identity.id2.fullName", "Me Myself");
    user_pref("mail.identity.id2.useremail", "me@home.example");
    user_pref("mail.server.server1.directory-rel", "[ProfD]ImapMail/imap.example.com");
    user_pref("mail.server.server1.hostname", "imap.example.com");
    user_pref("mail.server.server1.type", "imap");
    user_pref("mail.server.server1.userName", "me@example.com");
    user_pref("mail.server.server2.directory-rel", "[ProfD]ImapMail/imap.example-1.com");
    user_pref("mail.server.server2.hostname", "imap.example.com");
    user_pref("mail.server.server2.type", "imap");
    user_pref("mail.server.server2.userName", "me@home.example");
  JS

  # @return [ThunderbirdDesktop::Reply, nil] to a message with these headers,
  #   stored in +folder+; +nil+ headers leave it out of the store.
  def reply_to(headers, folder: work, id: 'it@x.example', subject: 'Plans', downloaded: true, all: false)
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, 'prefs.js'), prefs)
      store = File.join(dir, 'ImapMail', folder == work ? 'imap.example.com' : 'imap.example-1.com')
      FileUtils.mkdir_p(store)
      stored = "From - x\nX-Mozilla-Status: 0001\nMessage-ID: <#{id}>\n#{headers}\nFrom: body@x.example\n"
      stored = stored.gsub("\n", "\r\n")
      File.binwrite(File.join(store, 'INBOX'), headers ? stored : '')
      message = ThunderbirdDesktop::Mailbox::Message.new(
        id:, date: nil, from: nil, to: nil, subject:, folder: 'INBOX', folder_uris: [folder], attachments: [], body: '',
        downloaded:
      )
      backend = Object.new
      backend.define_singleton_method(:read) { |wanted| message if wanted == id }
      profile = ThunderbirdDesktop::Profile.new(dir:, variant: :override)
      yield backend, profile if block_given?
      described_class.for(id, backend:, profile:, all:)
    end
  end

  def plan = <<~H
    From: Mira Koskinen <mira@lumo.example>
    To: Me Myself <me@example.com>
    Cc: ilse@example.com, ME@example.com, Ilse <ILSE@example.com>
    References: <plan-1@lumo.example>
     <plan-2@example.com>
    In-Reply-To: <plan-2@example.com>
  H

  it 'answers the sender, from the identity the mail reached, in its thread' do
    reply = reply_to(plan)
    assert_equal ThunderbirdDesktop::Accounts::Identity.new(email: 'me@example.com', name: 'Me Myself'), reply.from
    assert_equal [['mira@lumo.example'], []], [reply.to, reply.cc]
    assert_equal 'Re: Plans', reply.subject
    assert_equal %w[plan-1@lumo.example plan-2@example.com it@x.example], reply.thread
    assert_equal 'Mira Koskinen', reply.author
    refute reply.own?
  end

  it 'adds the other recipients for all, each once and never the user' do
    assert_equal ['ilse@example.com'], reply_to(plan, all: true).cc
  end

  it 'answers a list mail at its Reply-To, from the account whose folder holds it' do
    reply = reply_to(<<~H, folder: personal, all: true)
      From: juha@riders.example
      To: Helsinki Cycling <riders@list.example>
      Reply-To: Helsinki Cycling <riders@list.example>
    H
    assert_equal 'me@home.example', reply.from.email
    assert_equal [['riders@list.example'], []], [reply.to, reply.cc]
    assert_equal 'juha@riders.example', reply.author
  end

  it "answers from the first of the user's addresses the mail names, whatever folder holds it" do
    assert_equal 'me@home.example', reply_to("From: ilse@example.com\nTo: me@home.example, me@example.com\n").from.email
  end

  it 'threads by In-Reply-To where there are no References' do
    assert_equal %w[a@x it@x.example], reply_to("From: a@x.example\nIn-Reply-To: <a@x>\n").thread
  end

  it "tells the user's own mail, and answers it all the same" do
    reply = reply_to("From: Me <ME@home.example>\nTo: mira@lumo.example\n", all: true)
    assert reply.own?
    assert_equal [['ME@home.example'], ['mira@lumo.example']], [reply.to, reply.cc]
  end

  it 'says what keeps a message from being answered' do
    { { downloaded: false } => ThunderbirdDesktop::NotDownloaded, { id: 'gloda:7' } => ThunderbirdDesktop::NoMessageId,
      { headers: nil } => ThunderbirdDesktop::NotStored }.each do |given, error|
      raised = assert_raises(error) { reply_to(given.fetch(:headers, plan), **given.except(:headers)) }
      assert_kind_of ThunderbirdDesktop::Error, raised
      assert_match(/this message/, raised.message)
    end
    reply_to(plan) { |backend, profile| assert_nil described_class.for('nope@x', backend:, profile:) }
  end

  it 'takes hostile headers for data: the draft made of them gets no header of its own' do
    reply = reply_to(<<~H, subject: "Hi\r\nBcc: evil@x.example")
      From: =?utf-8?Q?Mira=0D=0ABcc=3A_evil=40x.example?= <mira@lumo.example>
      Reply-To: support@xn--bnk-sna.example
      To: me@example.com
      References: <ok@x> <no-at-sign> <b\u00e4d@x>
    H
    assert_equal ['support@xn--bnk-sna.example'], reply.to, 'passed on as it came'
    assert_equal %w[ok@x it@x.example], reply.thread

    quote = ThunderbirdDesktop::ReplyDraft.quote(text: 'x', author: reply.author, date: nil)
    assert_equal 2, quote.lines.size
    draft = ThunderbirdDesktop::ReplyDraft.build(from: reply.from, to: reply.to, cc: reply.cc, subject: reply.subject,
                                                 thread: reply.thread, body: quote)
    assert_nil Mail.new(draft).bcc
    refute_match(/^Bcc:/i, draft)
  end

  it 'sets aside the addresses a draft would refuse, and answers the rest' do
    reply = reply_to(<<~H, all: true)
      From: mira@lumo.example
      To: me@example.com, "john.doe"@x.example
      Cc: ilse@example.com, root, bob@[192.168.1.1], a%40x.example%2Ceve@evil.example
    H
    assert_equal [['mira@lumo.example'], ['ilse@example.com']], [reply.to, reply.cc]
    assert_equal ['"john.doe"@x.example', 'root', 'bob@[192.168.1.1]', 'a%40x.example%2Ceve@evil.example'],
                 reply.skipped
    ThunderbirdDesktop::ReplyDraft.build(from: reply.from, to: reply.to, cc: reply.cc, subject: reply.subject,
                                         thread: reply.thread, body: 'x')

    reply = reply_to("From: mira@lumo.example\nReply-To: root\n")
    assert_equal [[], ['root']], [reply.to, reply.skipped], 'never the From instead'
    assert_empty reply_to(plan, all: true).skipped
  end

  it 'answers a sender whose name is in any mix of encodings' do
    { "=?UTF-8?Q?Fakt=C3=BAra?= \xE8aj" => "Faktúra \uFFFDaj", "J\xF6rg" => "J\uFFFDrg",
      '=?internal?Q?Hi?=' => '=?internal?Q?Hi?=' }.each do |name, author|
      headers = "From: #{name} <mira@lumo.example>\nTo: #{name} <me@home.example>, ilse@example.com\n".b
      reply = reply_to(headers, all: true)
      assert_equal [['mira@lumo.example'], ['ilse@example.com'], author], [reply.to, reply.cc, reply.author]
      assert_equal 'me@home.example', reply.from.email
    end
  end

  it "sets aside an address with a byte that can't be read, as it is another one" do
    reply = reply_to("From: mir\xE1@lumo.example\nTo: ilse@ex\xE1mple.com\n".b, all: true)
    assert_equal [[], [], ["mir\uFFFD@lumo.example", "ilse@ex\uFFFDmple.com"]], [reply.to, reply.cc, reply.skipped]
  end

  it 'answers a mail to a large group fast' do
    group = (1..3000).map { "p#{_1}@x.example" }
    began = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    reply = reply_to("From: mira@lumo.example\nTo: Team: #{group.join(', ')};\n", all: true)
    assert_equal group, reply.cc
    # By the mail gem's decoded, each reading of To takes 30 s.
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - began, :<, 5
  end

  it 'names no recipient when the original has no readable sender' do
    ["To: me@example.com\n", "From: <<<>>>,,@@\n", "From: undisclosed-recipients:;\n"].each do |headers|
      reply = reply_to(headers)
      assert_empty reply.to
      assert_equal 'The sender', reply.author
      refute reply.own?
    end
  end
end
