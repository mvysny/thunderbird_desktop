# frozen_string_literal: true

describe ThunderbirdDesktop::MailtoUri do
  Uri = ThunderbirdDesktop::MailtoUri

  it 'keeps @ literal in the recipient and needs no query for a bare to' do
    assert_equal 'mailto:a@x.com', Uri.build(to: ['a@x.com'])
  end

  it 'percent-encodes structural characters and newlines in the body' do
    uri = Uri.build(to: ['a@x.com'], subject: 'Re: hi', body: "Line 1\nB & C?")
    # Conservative: everything outside the address-safe set is encoded (`:`→%3A
    # too), so nothing structural can slip through; Thunderbird decodes it back.
    assert_equal 'mailto:a@x.com?subject=Re%3A%20hi&body=Line%201%0AB%20%26%20C%3F', uri
  end

  it 'structurally defuses a body that tries to smuggle a bcc' do
    uri = Uri.build(to: ['a@x.com'], body: 'hi&bcc=evil@attacker.com')
    # The injected &bcc= is encoded, so it is body text, not a real header.
    refute_match(/&bcc=evil/, uri)
    assert_match(/%26bcc%3Devil/, uri)
  end

  it 'joins multiple recipients with a literal comma, each encoded' do
    uri = Uri.build(to: ['a@x.com', 'b@y.com'], cc: ['c@z.com'])
    assert_equal 'mailto:a@x.com,b@y.com?cc=c@z.com', uri
  end

  it 'encodes a multibyte body byte-wise' do
    uri = Uri.build(to: ['a@x.com'], body: 'café')
    assert_equal 'mailto:a@x.com?body=caf%C3%A9', uri
  end

  it 'refuses a recipient that is not one bare address' do
    ['a@x.com, eve@evil.com', 'a@x.com;eve@evil.com', 'A <a@x.com>', "a@x.com\nb@y.com", 'a@x.com b@y.com', 'mira', '',
     "a\xFF@x.com", 'a%40x.com%2Ceve@evil.com', '=?utf-8?q?eve=40evil.com=2C?=a@x.com',
     'a@=?utf-8?q?x.com=2Ceve?=.evil.com'].each do |bad|
      %i[to cc bcc].each do |field|
        assert_raises(ThunderbirdDesktop::InvalidAddress, bad) { Uri.build(**{ to: [] }, field => ['ok@x.com', bad]) }
      end
    end
    ["a\uFFFD@x.com", "a\xFF@x.com".b].each do |bad| # a byte that couldn't be read
      assert_raises(ThunderbirdDesktop::InvalidAddress, bad) { Uri.build(to: [bad]) }
    end
    assert_equal 'mailto:a%3Db.com@x.com', Uri.build(to: ['a=b.com@x.com'])
    assert_equal "mailto:o'b+tag@x.com".sub("'", '%27').sub('+', '%2B'), Uri.build(to: ["o'b+tag@x.com"])
  end

  it 'takes a recipient in any encoding' do
    assert_equal 'mailto:m%C3%A1@x.com', Uri.build(to: ['má@x.com'.b])
    assert_equal 'mailto:m%E1@x.com', Uri.build(to: ['má@x.com'.encode('ISO-8859-1')])
  end
end
