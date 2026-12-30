# frozen_string_literal: true

require 'mail'

# The counts are what Thunderbird 162.0 and 153.7.0 gave: spec/live/mailbox_spec.rb.
describe ThunderbirdDesktop::MimeParts do
  # @param parts [Array<String>] each part's source; +nil+ is a boundary right after another.
  # @return [Array<String>] each counted part's content.
  def parts(*parts, close: "--b--\n")
    body = parts.map { "--b\n#{"#{_1}\n" if _1}" }.join
    mail = "Content-Type: multipart/mixed; boundary=b\n\npreamble\n#{body}#{close}".gsub("\n", "\r\n")
    described_class.of(Mail.new(mail)).map { _1.body.decoded.strip }
  end

  it 'counts an empty part if an empty line ends its headers' do
    text = "Content-Type: text/plain\n\n"
    assert_equal %w[a b], parts("#{text}a", "#{text}b")
    assert_equal ['', 'a', '', '', 'b'], parts('', "#{text}a", '', "\n\n", "#{text}b")
    assert_equal ['', 'b'], parts("Content-Type: application/pdf; name=a.pdf\n", "#{text}b")
    assert_equal %w[a b], parts(nil, "#{text}a", nil, nil, ' ', 'Content-Type: application/pdf; name=a.pdf', "#{text}b")
  end

  it 'stops at the closing boundary, or at the end without one' do
    assert_equal %w[a], parts("\na", close: "--b--  \n--b\n\nlate\n--b--\n")
    assert_equal ['a', '', 'b'], parts("\na", '', "\nb", close: '')
    assert_equal %w[a --bc], parts("\na", "\n--bc")
    # Any white space may follow a boundary.
    assert_equal %w[a], parts("\na", close: "--b-- \f\v\n--b\n\nlate\n--b--\n")
    mail = "Content-Type: multipart/mixed; boundary=b\n\n--b\f\n\na\n--b\v\n\nb\n--b--"
    assert_equal(%w[a b], described_class.of(Mail.new(mail)).map { _1.body.decoded.strip })
  end

  it 'finds a boundary that is not ASCII, in any charset' do
    ["\xC3\xA9(", "\xE9\xFF"].map(&:b).each do |boundary|
      ["boundary=\"#{boundary}\"", "charset=x;\r\n boundary=#{boundary}"].each do |parameter|
        mail = Mail.new("Subject: x\r\nContent-Type: multipart/mixed; ".b + parameter +
                        "\r\n\r\n--#{boundary}\r\n\r\na\r\n--#{boundary}--\r\n".b)
        assert_equal(%w[a], described_class.of(mail).map { _1.body.decoded.strip }, parameter)
      end
    end
  end

  it 'has none for what is no multipart, or names no boundary' do
    assert_empty described_class.of(Mail.new("Subject: x\r\n\r\n--b\r\n"))
    assert_empty described_class.of(Mail.new("Content-Type: multipart/mixed\r\n\r\n--b\r\n\r\nhi\r\n--b--"))
  end
end
