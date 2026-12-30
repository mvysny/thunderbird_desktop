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

  it 'raises an error of its own for a mail nested too deep' do
    tree = (1..5000).map { "Content-Type: multipart/mixed; boundary=b#{_1}\n\n--b#{_1}\n" }.join
    assert_raises(described_class::TooDeep) { described_class.parse(mail("#{tree}Content-Type: text/plain\n\nhi\n")) }
  end
end
