# frozen_string_literal: true

# The attachment list against what Gloda's attachmentInfos listed for the same
# trees at top level: the Apple Mail, Outlook and odd-leaf shapes of
# spec/live/mail/*.eml, cut down. spec/live/mailbox_spec.rb asks a real Gloda.
describe ThunderbirdDesktop::ForwardedMail do
  # @param tree [String] the forwarded mail's MIME entity, boundaries "A", "B", "C".
  # @return [String] the whole mail.
  def mail(tree) = "From: sami@example.com\nSubject: Quote\nMIME-Version: 1.0\n#{tree}".gsub("\n", "\r\n")

  # @return [Array<String>] the listed names.
  def listed(tree) = described_class.parse(mail(tree)).attachments.map(&:name)

  it 'lists an Apple Mail attachment that sits inside the HTML alternative' do
    tree = <<~MIME
      Content-Type: multipart/alternative; boundary="A"

      --A
      Content-Type: text/plain

      the quote, as promised
      --A
      Content-Type: multipart/mixed; boundary="B"

      --B
      Content-Type: text/html

      <p>the quote, as promised</p>
      --B
      Content-Disposition: inline; filename=quote.pdf
      Content-Type: application/pdf; name="quote.pdf"

      %PDF-1.4
      --B
      Content-Type: text/html

      <p>Sami</p>
      --B--
      --A--
    MIME

    assert_equal ['quote.pdf'], listed(tree)
  end

  it "keeps Outlook's cid: signature image as body but lists an inline image under mixed" do
    tree = <<~MIME
      Content-Type: multipart/mixed; boundary="A"

      --A
      Content-Type: multipart/related; boundary="B"

      --B
      Content-Type: multipart/alternative; boundary="C"

      --C
      Content-Type: text/plain

      Claims Team
      --C
      Content-Type: text/html

      <img src="cid:image001.png@x">
      --C--
      --B
      Content-Type: image/png; name="image001.png"
      Content-Disposition: inline; filename="image001.png"
      Content-ID: <image001.png@x>

      png
      --B--
      --A
      Content-Type: application/pdf; name="claim-form.pdf"
      Content-Disposition: attachment; filename="claim-form.pdf"

      %PDF-1.4
      --A
      Content-Type: image/png; name="image002.png"
      Content-Disposition: inline; filename="image002.png"
      Content-ID: <image002.png@x>

      png
      --A
      Content-Type: application/ms-tnef; name="winmail.dat"
      Content-Disposition: attachment; filename="winmail.dat"

      tnef
      --A--
    MIME

    assert_equal %w[claim-form.pdf image002.png winmail.dat], listed(tree)
  end

  it "lists a nameless attachment as Gloda's Part path, and keeps an unnamed footer as body" do
    tree = <<~MIME
      Content-Type: multipart/mixed; boundary="A"

      --A
      Content-Type: text/plain

      your statement
      --A
      Content-Type: text/plain
      Content-Disposition: attachment

      account summary
      --A
      Content-Type: text/csv; name="statement.csv"

      invoice,total
      --A
      Content-Type: text/plain; name="notes.txt"
      Content-Disposition: inline; filename="notes.txt"

      no late fee
      --A
      Content-Type: application/octet-stream

      bytes
      --A
      Content-Type: text/plain

      Do not reply.
      --A--
    MIME

    assert_equal ['Part 1.2', 'statement.csv', 'notes.txt', 'Part 1.5'], listed(tree)
    body_parts = described_class.parse(mail(tree)).body_parts
    assert_equal(['your statement', 'Do not reply.'], body_parts.map { _1.decoded.strip })
  end

  it 'names a forward without a file name as Gloda does' do
    tree = <<~MIME
      Content-Type: multipart/mixed; boundary="A"

      --A
      Content-Type: message/rfc822
      Content-Disposition: attachment

      Subject: Inner

      hi
      --A
      Content-Type: message/rfc822; name="terms.eml"

      Subject: Terms

      hi
      --A--
    MIME

    assert_equal %w[ForwardedMessage.eml terms.eml], listed(tree)
  end

  it "names one by its subject's first line if its Content-Type has a charset" do
    text = 'Content-Type: text/plain; charset=UTF-8'
    { "Subject: Lunch on Friday\n#{text}" => 'Lunch on Friday.eml',
      "Subject: =?UTF-8?Q?=C5=BDiados=C5=A5?=\n =?UTF-8?Q?_o_z=C4=BEavu?=\n#{text}" => 'Žiadosť.eml',
      "Subject: =?UTF-8?Q?a=0D=0AX=3A_b?=\n#{text}" => 'aX: b.eml',
      "Subject: \xE1 raw\n#{text}" => "\uFFFD raw.eml",
      "Subject:\n#{text}" => '.eml',
      text => 'ForwardedMessage.eml',
      "Subject: Lunch\nContent-Type: text/plain" => 'ForwardedMessage.eml' }.each do |headers, name|
      ['', '; filename=""'].each do |file|
        tree = "Content-Type: multipart/mixed; boundary=\"A\"\n\n--A\nContent-Type: message/rfc822\n" \
               "Content-Disposition: attachment#{file}\n\n"
        assert_equal [name], listed("#{tree}#{headers}\n\nhi\n--A--\n".b), headers
      end
    end
  end

  it 'reads a subject in any mix of encodings, as valid UTF-8' do
    { '=?UTF-8?Q?Fakt=C3=BAra?= 4471' => 'Faktúra 4471',
      "=?UTF-8?Q?Fakt=C3=BAra?= za \xE8aj" => "Faktúra za \uFFFDaj", # mail.subject raises
      "Fakt\xFAra" => "Fakt\uFFFDra",
      "Faktúra\r\n za čaj" => 'Faktúra za čaj',
      "=?iso-8859-1?Q?Fakt\xFAra?= za \xE8aj" => "Faktúra za \uFFFDaj", # a raw byte in the word too
      # A space between two words is not part of the text (RFC 2047, 6.2).
      '=?ISO-2022-JP-2?B?YWJjZA==?= =?UTF-8?Q?Fakt=C3=BAra?=' => '=?ISO-2022-JP-2?B?YWJjZA==?=Faktúra',
      '=?internal?Q?Hi?= 4471' => '=?internal?Q?Hi?= 4471',
      '=?big5?B?=?UTF-16LE?B?YQ==?=' => '=?big5?B?=?UTF-16LE?B?YQ==?=', # a word in a word
      '' => '' }.each do |sent, subject|
      forward = described_class.parse('Subject: '.b + sent.b + "\r\n\r\nHello".b)
      assert_equal subject, forward.subject
      assert_predicate forward.subject, :valid_encoding?
    end
    assert_predicate described_class.parse('Subject: =?UTF8-KDDI?B?68q5?=').subject, :valid_encoding? # no such letters
    assert_nil described_class.parse("From: sami@example.com\r\n\r\nHello").subject
  end

  it 'reads the people in any mix of encodings, as valid UTF-8' do
    { "=?UTF-8?Q?Fakt=C3=BAra?= \xE8aj <a@x.example>" => "\"Faktúra \uFFFDaj\" <a@x.example>", # mail[:from] raises
      '=?internal?Q?Hi?= <a@x.example>' => '=?internal?Q?Hi?= <a@x.example>', # so does this
      "J\xF6rg <a@x.example>" => "\"J\uFFFDrg\" <a@x.example>",
      "=?iso-8859-1?Q?J\xF6rg M\xFCller?= <a@x.example>" => '"Jörg Müller" <a@x.example>',
      '=?UTF-8?Q?Smith=2C_J=C3=B6rg?= <a@x.example>, b@x.example' => '"Smith, Jörg" <a@x.example>, b@x.example',
      'Team: a@x.example, b@x.example;' => 'Team: a@x.example, b@x.example;',
      'a@x.example (Ann)' => 'a@x.example (Ann)',
      '"=?internal?Q?a, b?=" <a@x.example>' => '"=?internal?Q?a, b?=" <a@x.example>',
      "=?UTF-8?Q?J=C3=B6rg?= \xE8 <<a@x.example" => "Jörg \uFFFD <<a@x.example", # no addresses
      '' => '' }.each do |sent, people|
      forward = described_class.parse("From: #{sent}\r\nTo: #{sent}\r\nCc: #{sent}\r\n\r\nHello".b)
      assert_equal [people] * 3, [forward.from, forward.to, forward.cc], sent.inspect
      assert_equal [Encoding::UTF_8, true], [forward.from.encoding, forward.from.valid_encoding?], sent.inspect
    end
    none = described_class.parse("Subject: Hi\r\n\r\nHello")
    assert_equal [nil, nil, nil], [none.from, none.to, none.cc]
  end

  it 'shows no address that an encoded name only seems to have' do
    boss = '=?UTF-8?Q?Boss_=3Cboss=40corp.example=3E=2C?='
    { "#{boss} <eve@x.example>" => '"Boss <boss@corp.example>," <eve@x.example>',
      "#{boss} <<eve@x.example" => "#{boss} <<eve@x.example" }.each do |sent, people|
      assert_equal people, described_class.parse("From: #{sent}\r\n\r\nHello").from
    end
    # Nor hides one between what looks like a word's ends.
    sent = '=?UTF-8?Q?a <a@x.example>, b?= <b@x.example>'
    assert_equal %w[a@x.example b@x.example],
                 described_class.parse("To: #{sent}\r\n\r\nHello").to.scan(/<(.*?)>/).flatten
  end

  it 'leaves a word encoded that stands for an address and shows another' do
    { 'Boss <boss@corp.example>' => ', <e@x.example>', 'boss@corp.example,' => '@x.example',
      'boss@corp.example' => ', e@x.example' }.each do |hidden, rest|
      word = "=?UTF-8?B?#{[hidden].pack('m0')}?="
      from = described_class.parse("From: #{word}#{rest}\r\n\r\nHello").from
      assert_equal "#{word}#{rest.delete('<>')}", from
      named = described_class.parse("From: =?UTF-8?Q?J=C3=B6rg?= <#{word}@x.example>\r\n\r\nHello").from
      assert_equal "\"Jörg\" <#{word}@x.example>", named
    end
    # One that shows no other is read.
    assert_equal 'jörg@x.example', described_class.parse("From: =?UTF-8?Q?j=C3=B6rg?=@x.example\r\n\r\nHello").from
  end

  it 'gives the people on one line' do
    { '=?UTF-8?Q?Boss=0D=0ASubject:_hi?= <a@x.example>' => '"Boss Subject: hi" <a@x.example>',
      '=?UTF-8?Q?Boss=0ASubject:_hi?= <<a@x.example' => 'Boss Subject: hi <<a@x.example', # no addresses
      "Ann [HR] <ann@x.example>,\r\n Bob <bob@x.example>" => 'Ann [HR] <ann@x.example>, Bob <bob@x.example>',
      "=?UTF-8?Q?a\r\n b?= <a@x.example>" => 'a b <a@x.example>',
      "Ann <ann@x.example>,\r\n\tBob <bob@x.example>" => 'Ann <ann@x.example>, Bob <bob@x.example>' }.each do |sent, to|
      assert_equal to, described_class.parse("To: #{sent}\r\n\r\nHello").to, sent.inspect
    end
  end

  it 'reads a large group fast' do
    group = "Team: #{(1..3000).map { "p#{_1}@x.example" }.join(', ')};"
    began = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    assert_equal "b@x.example, #{group}", described_class.parse("To: b@x.example, #{group}\r\n\r\nHello").to
    # By the mail gem's decoded, it takes 30 s.
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - began, :<, 5
  end

  it "names a forward by its subject also if that can't be decoded" do
    ['=?big5?B?=?UTF-16LE?B?YQ==?=', '=?internal?Q?Hi?='].each do |subject|
      tree = "Content-Type: message/rfc822\n\nSubject: #{subject}\nContent-Type: text/plain; charset=utf-8\n\nHello"
      assert_equal ["#{subject}.eml"], listed(tree)
    end
  end

  it 'takes the next name for an empty one' do
    tree = <<~MIME
      Content-Type: multipart/mixed; boundary="A"

      --A
      Content-Type: application/pdf; name="terms.pdf"
      Content-Disposition: attachment; filename=""

      %PDF-1.4
      --A
      Content-Type: application/pdf
      Content-Disposition: attachment; filename=""

      %PDF-1.4
      --A--
    MIME

    assert_equal ['terms.pdf', 'Part 1.2'], listed(tree)
  end

  it 'takes a header of encoded words beside raw Latin-1' do
    name = "=?UTF-8?Q?=C5=A1?=\xE9.pdf".b
    { "Content-Disposition: attachment; filename=\"#{name}\"" => "š\uFFFD.pdf",
      "Content-Type: application/pdf\nContent-Location: #{name}" => 'Part 1.1' }.each do |headers, name_listed|
      tree = "Content-Type: multipart/mixed; boundary=\"A\"\n\n--A\n#{headers}\n\n%PDF\n--A--\n".b
      assert_equal [name_listed], listed(tree), headers.inspect
    end
  end

  it "takes no Content-Location for a file's name, as an HTML's is then its text" do
    html = "Content-Type: text/html\nContent-Location: index.html\n\n<p>hi</p>"
    ["Content-Type: multipart/related; boundary=\"A\"\n\n--A\n#{html}\n--A--\n",
     "Content-Type: multipart/mixed; boundary=\"A\"\n\n--A\n#{html}\n--A--\n", "#{html}\n"].each do |tree|
      forward = described_class.parse(mail(tree))
      assert_equal([[], ['<p>hi</p>']], [forward.attachments, forward.body_parts.map { _1.decoded.strip }], tree)
    end
    pdf = "Content-Type: application/pdf\nContent-Location: doc.pdf\n\n%PDF"
    assert_equal ['Part 1.1'], listed("Content-Type: multipart/mixed; boundary=\"A\"\n\n--A\n#{pdf}\n--A--\n")
  end

  # @param outer [String] the multipart/appledouble's further headers.
  # @param parts [Array<String>] its parts.
  # @param sub_type [String] of what it is in.
  # @return [Array<Array(String, String, String)>] what is listed: name, type, content.
  def apple_double(outer, *parts, sub_type: 'mixed')
    double = "Content-Type: multipart/appledouble; boundary=\"B\"\n#{outer}\n" \
             "#{parts.map { "--B\n#{_1}\n" }.join}--B--\n"
    tree = "Content-Type: multipart/#{sub_type}; boundary=\"A\"\n\n" \
           "--A\nContent-Type: text/plain\n\nhi\n--A\n#{double}--A--\n"
    described_class.parse(mail(tree)).attachments.map { |a| [a.name, a.content_type, a.part.decoded.strip] }
  end

  it "lists a Mac's file once, by the name and type that Gloda gives, and opens it and not its resource fork" do
    named = ->(type, name) { "Content-Type: #{type}; name=#{name}\n\n#{type}" }
    fork = named.call('application/applefile', 'a.xls')
    file = named.call('application/pdf', 'a.pdf')
    bare = "Content-Type: application/pdf\n\napplication/pdf"
    %w[mixed related alternative].each do |sub_type|
      assert_equal [%w[a.pdf application/pdf application/pdf]], apple_double('', fork, file, sub_type:)
    end
    assert_equal [%w[a.xls application/applefile application/pdf]], apple_double('', fork, bare)
    outer = "Content-Disposition: attachment; filename=b.pdf\n"
    assert_equal [%w[b.pdf multipart/appledouble application/pdf]], apple_double(outer, fork, file)
    marked = %w[application/applefile application/pdf].map do |type|
      "Content-Type: #{type}\nContent-Disposition: attachment; filename=c.pdf\n\n#{type}"
    end
    assert_equal [%w[c.pdf multipart/appledouble application/pdf]],
                 apple_double("Content-Disposition: inline\n", *marked)
    # Not a pair: the parts are listed as in any multipart.
    assert_equal [%w[a.pdf application/pdf application/pdf]], apple_double('', file)
    assert_equal %w[a.xls a.pdf a.pdf], apple_double('', fork, file, file).map(&:first)
    # Nor as the whole mail.
    whole = "Content-Type: multipart/appledouble; boundary=B\n\n--B\n#{fork}\n--B\n#{file}\n--B--\n"
    assert_equal %w[a.xls a.pdf], listed(whole)
  end

  it "takes a Mac's text without a name for the body" do
    tree = "Content-Type: multipart/mixed; boundary=\"A\"\n\n--A\n" \
           "Content-Type: multipart/appledouble; boundary=\"B\"\n\n" \
           "--B\nContent-Type: application/applefile\n\nfork\n--B\nContent-Type: text/plain\n\nhi\n--B--\n--A--\n"
    forward = described_class.parse(mail(tree))
    assert_equal([[], ['hi']], [forward.attachments, forward.body_parts.map { _1.decoded.strip }])
  end

  # @param html [String]
  # @param parts [Array<String>] each a type, a name and a Content-ID.
  # @return [String]
  def related(html, *parts)
    leaves = parts.map do |part|
      type, name, id = part.split
      "Content-Type: #{type}; name=\"#{name}\"\nContent-Disposition: inline\nContent-ID: <#{id}>\n\ndata\n"
    end
    "Content-Type: multipart/related; boundary=\"A\"\n\n" \
      "#{["Content-Type: text/html\n\n#{html}\n", *leaves].map { "--A\n#{_1}" }.join}--A--\n"
  end

  it 'lists what is beside an HTML, but no image that it shows' do
    parts = ['image/png logo.png logo@x', 'image/png map.png map@x', 'application/pdf offer.pdf offer@x',
             'image/heic photo.heic photo@x', 'application/octet-stream sign.jpg sign@x']
    html = %w[logo offer photo sign].map { "<img src=\"cid:#{_1}@x\">" }.join
    assert_equal %w[map.png offer.pdf photo.heic], listed(related(html, *parts))
  end

  it 'lists an image that the HTML only seems to show' do
    ['<img src=cid:logo@x>', "<img alt=a\nsrc='CID:logo@x'>", '<td background="cid:logo@x">',
     '<img src="cid:logo@x" alt="I <3 you">'].each do |html|
      assert_empty listed(related(html, 'image/png logo.png logo@x')), html
    end
    ['cid:logo@x', '<p>="cid:logo@x"</p>', '<img src="cid:logo@xy">', '<img src="cid:LOGO@x">',
     '<!-- <img src="cid:logo@x"> -->', '<!-- <img src="cid:logo@x">',
     '<p style="background:url(cid:logo@x)">'].each do |html|
      assert_equal ['logo.png'], listed(related(html, 'image/png logo.png logo@x')), html
    end
    # Two with one id: the last is shown.
    assert_equal ['a.png'], listed(related('<img src="cid:i@x">', 'image/png a.png i@x', 'image/png b.png i@x'))
  end

  it 'hides an image that the HTML shows even if it is marked as an attachment' do
    tree = related('<img src="cid:logo@x">', 'image/png logo.png logo@x', 'image/png map.png map@x')
    assert_equal ['map.png'], listed(tree.gsub('Disposition: inline', 'Disposition: attachment'))
  end

  it 'lists no image or text without a name that is beside an HTML, but any other file' do
    tree = related('<p>hi</p>', 'image/png logo.png logo@x', 'text/css style.css style@x', 'application/pdf a.pdf a@x')
    assert_equal ['Part 1.4'], listed(tree.gsub(/; name=".*?"/, ''))
  end

  it 'goes by the HTML that start names, and by none if no part has that id' do
    tree = related('<img src="cid:a@x">', 'text/html root.html root@x', 'image/png a.png a@x', 'image/png b.png b@x')
           .sub("; name=\"root.html\"\nContent-Disposition: inline", '').sub("\n\ndata", "\n\n<img src=\"cid:b@x\">")
    { '' => %w[b.png], '; start="<root@x>"' => %w[a.png], '; start=root@x' => %w[a.png],
      '; start="<other@x>"' => %w[a.png b.png], '; start=""' => %w[a.png b.png] }.each do |start, names|
      assert_equal names, listed(tree.sub('boundary="A"') { "#{_1}#{start}" }), start
    end
  end

  it 'lists what is beside an HTML in an unknown encoding' do
    tree = related('<img src="cid:logo@x">', 'image/png logo.png logo@x', 'application/pdf offer.pdf offer@x')
    assert_includes listed(tree.sub('text/html') { "#{_1}\nContent-Transfer-Encoding: x-unknown" }), 'offer.pdf'
  end

  it 'reads a long HTML once, however many multiparts it is in' do
    html = "Content-Type: text/html\n\n#{"<p>a</p>\n" * 100_000}"
    tree = (1..100).reduce(html) do |inner, i|
      "Content-Type: multipart/related; boundary=b#{i}x\n\n--b#{i}x\n#{inner}\n--b#{i}x\n" \
        "Content-Type: image/png; name=#{i}.png\nContent-ID: <i@x>\n\ndata\n--b#{i}x--\n"
    end
    began = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    assert_equal 100, listed(tree).size
    # Read once per multipart, it takes 15 s.
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - began, :<, 5
  end

  it 'takes a text without a Content-Type for the body, of the whole mail or of a part' do
    { "\nš, as it is" => 'š, as it is',
      "Content-Transfer-Encoding: base64\n\n#{['š in base64'].pack('m0')}" => 'š in base64',
      "Content-Transfer-Encoding: quoted-printable\n\n=C5=A1 quoted" => 'š quoted' }.each do |text, body|
      [text, "Content-Type: multipart/mixed; boundary=\"A\"\n\n--A\n#{text}\n--A--\n"].each do |tree|
        assert_empty listed(tree)
        assert_equal([body.b], described_class.parse(mail(tree)).body_parts.map { _1.decoded.b.strip })
      end
    end
  end

  it "doesn't list an invitation's unnamed text/calendar alternative" do
    tree = <<~MIME
      Content-Type: multipart/alternative; boundary="A"

      --A
      Content-Type: text/plain

      two hours to plan the offsite
      --A
      Content-Type: text/calendar; method=REQUEST

      BEGIN:VCALENDAR
      END:VCALENDAR
      --A--
    MIME

    assert_empty listed(tree)
  end

  it 'numbers a part without a name after an empty one as Thunderbird does' do
    tree = <<~MIME
      Content-Type: multipart/mixed; boundary="A"

      --A
      Content-Type: text/plain

      hi
      --A

      --A
      Content-Type: application/octet-stream

      bytes
      --A--
    MIME

    assert_equal ['Part 1.3'], listed(tree)
  end

  it 'raises an error of its own for a mail nested too deep' do
    tree = (1..5000).map { "Content-Type: multipart/mixed; boundary=b#{_1}\n\n--b#{_1}\n" }.join
    assert_raises(described_class::TooDeep) { described_class.parse(mail("#{tree}Content-Type: text/plain\n\nhi\n")) }
  end
end
