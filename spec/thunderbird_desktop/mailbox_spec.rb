# frozen_string_literal: true

require 'tmpdir'
require 'fileutils'
require 'sqlite3'
require 'json'

# End to end over a synthetic profile: a Gloda index, prefs.js mapping the
# account, and the mbox holding one message's bytes.
describe ThunderbirdDesktop::Mailbox do
  def account = 'imap://me%40example.com@imap.example.com'

  # Gloda's attachmentInfos for <att@x>, in listing order.
  def infos
    [['notes.txt', 'text/plain', 24, '1.2', nil, false],
     ['secret.p7m', 'application/pkcs7-mime', 4, '1.3', nil, false],
     ['Deleted: old.pdf', 'text/x-moz-deleted', 90, '1.4', nil, false],
     ['ForwardedMessage.eml', 'message/rfc822', 0, '1.5', nil, false],
     ['cloud.pdf', 'application/pdf', 0, '1.6', 'https://files.example.com/x', true],
     ['invite.ics', 'application/ics', 40, '1.6', nil, false],
     ['gone.bin', 'application/octet-stream', 40, '1.9', nil, false]]
  end

  def stored_message
    <<~MSG.gsub("\n", "\r\n")
      From - Sat Oct 10 09:11:07 2026
      X-Mozilla-Status: 0001
      Message-ID: <att@x>
      From: Alice <a@example.com>
      Content-Type: multipart/mixed; boundary="B"

      --B
      Content-Type: text/plain; charset=utf-8

      See attached.
      --B
      Content-Type: text/plain; charset=iso-8859-1; name="notes.txt"
      Content-Transfer-Encoding: base64

      #{["line one\ncaf\xE9 two".b].pack('m0')}
      --B
      Content-Type: application/pkcs7-mime; name="secret.p7m"

      xxxx
      --B
      Content-Type: text/x-moz-deleted; name="Deleted: old.pdf"

      You deleted an attachment from this message.
      --B
      Content-Type: message/rfc822
      Content-Disposition: attachment; filename="ForwardedMessage.eml"

      From: Lea <lea@example.com>
      Subject: Hakemus
      Content-Type: multipart/mixed; boundary="C"

      --C
      Content-Type: text/plain

      My CV is attached.
      --C
      Content-Type: text/plain; name="references.txt"
      Content-Disposition: attachment; filename="references.txt"

      Ask Mira at Lumo.
      --C
      Content-Type: message/rfc822
      Content-Disposition: attachment; filename="Earlier.eml"

      Subject: Portfolio
      Content-Type: multipart/mixed; boundary="F"

      --F
      Content-Type: text/plain

      My portfolio.
      --F
      Content-Type: text/plain; name="portfolio.txt"
      Content-Disposition: attachment; filename="portfolio.txt"

      Two shop sites.
      --F
      Content-Type: application/pgp-encrypted; name="key.asc"
      Content-Disposition: attachment; filename="key.asc"

      xxxx
      --F--
      --C--
      --B
      Content-Type: application/ics; name="invite.ics"

      BEGIN:VCALENDAR
      --B--
    MSG
  end

  # @param messages [Boolean] whether the index holds any.
  # @param stored [String, nil] what the offline store holds.
  def with_mailbox(messages: true, stored: stored_message)
    Dir.mktmpdir do |dir|
      db = SQLite3::Database.new(File.join(dir, 'global-messages-db.sqlite'))
      db.execute_batch(<<~SQL)
        CREATE TABLE messagesText_content(docid INTEGER PRIMARY KEY, c0body, c1subject, c2attachmentNames, c3author, c4recipients);
        CREATE TABLE messages(id INTEGER PRIMARY KEY, folderID INTEGER, date INTEGER, headerMessageID TEXT, deleted INTEGER, jsonAttributes TEXT);
        CREATE TABLE folderLocations(id INTEGER PRIMARY KEY, folderURI TEXT, dirtyStatus INTEGER, name TEXT, indexingPriority INTEGER);
        CREATE TABLE attributeDefinitions(id INTEGER PRIMARY KEY, attributeType INTEGER, extensionName TEXT, name TEXT, parameter BLOB);
        INSERT INTO attributeDefinitions VALUES (51,0,'built-in','attachmentInfos',NULL);
        INSERT INTO folderLocations VALUES (1,'#{account}/INBOX',0,'Posteingang',50);
        INSERT INTO folderLocations VALUES (2,'#{account}/Trash',0,'Papierkorb',-1);
        INSERT INTO folderLocations VALUES (3,'#{account}/Work/Old',0,'Old',20);
        INSERT INTO folderLocations VALUES (4,'#{account}/Home/Old',0,'Old',-1);
      SQL
      if messages
        db.execute_batch(<<~SQL)
          INSERT INTO messagesText_content VALUES (1,'See attached.','Files','notes.txt','Alice <a@example.com>','me@example.com');
          INSERT INTO messagesText_content VALUES (2,'No id here.','Files again','','Bob','me@example.com');
          INSERT INTO messagesText_content VALUES (3,NULL,'Photos',NULL,'Carol','me@example.com');
          INSERT INTO messagesText_content VALUES (4,'Hi','Plain','','Dan','me@example.com');
        SQL
        [['att@x', infos], ['', infos], ['hdr@x', []], ['bare@x', []]].each_with_index do |(id, atts), i|
          db.execute('INSERT INTO messages VALUES (?,?,?,?,0,?)',
                     [i + 1, i == 3 ? 3 : 1, 1_600_000_000_000_000 + i, id, JSON.generate('51' => atts)])
        end
      end
      db.close
      File.write(File.join(dir, 'prefs.js'), <<~JS)
        user_pref("mail.server.server1.directory-rel", "[ProfD]ImapMail/imap.example.com");
        user_pref("mail.server.server1.hostname", "imap.example.com");
        user_pref("mail.server.server1.type", "imap");
        user_pref("mail.server.server1.userName", "me@example.com");
      JS
      FileUtils.mkdir_p(File.join(dir, 'ImapMail', 'imap.example.com'))
      File.binwrite(File.join(dir, 'ImapMail', 'imap.example.com', 'INBOX'), stored) if stored
      gloda = ThunderbirdDesktop::Gloda.new(gloda_path: File.join(dir, 'global-messages-db.sqlite'),
                                            cache_dir: File.join(dir, 'c'))
      yield described_class.new(backend: ThunderbirdDesktop::Gloda::Mail.new(gloda:),
                                profile: ThunderbirdDesktop::Profile.new(dir:, variant: :override)), dir
    ensure
      gloda&.close
    end
  end

  describe '#search' do
    it 'says whether there is more, and whose Trash was not searched' do
      with_mailbox do |mailbox|
        page = mailbox.search(query: 'files', limit: 1)
        assert_equal 1, page.hits.size
        assert page.more?
        assert_equal ['me@example.com'], page.unsearched_trash
        assert_empty page.excluded_folders

        page = mailbox.search(query: 'files', limit: 2)
        assert_equal 2, page.hits.size
        refute page.more?
        assert_empty mailbox.search(query: 'zzznope', limit: 2).hits
      end
    end

    it 'finds a folder by any of its names, and tells which of them it could not search' do
      with_mailbox do |mailbox|
        assert_equal %w[hdr@x gloda:2 att@x], mailbox.search(folder: 'posteingang', limit: 9).hits.map(&:id)

        page = mailbox.search(folder: 'Old', limit: 9)
        assert_equal ['bare@x'], page.hits.map(&:id)
        assert_equal ['Home/Old'], page.excluded_folders.map(&:path)
      end
    end

    it 'raises where a search could find nothing' do
      with_mailbox do |mailbox|
        error = assert_raises(ThunderbirdDesktop::UnknownFolder) { mailbox.search(folder: 'Nope', limit: 9) }
        assert_equal %w[INBOX Trash Work/Old Home/Old], error.folders.map(&:path)

        error = assert_raises(ThunderbirdDesktop::FolderNotIndexed) { mailbox.search(folder: 'trash', limit: 9) }
        assert_equal [:trash], error.folders.map(&:role)
        assert_match(/keeps Trash \(me@example.com\) out/, error.message)
      end
    end

    it 'raises for an empty index, whatever the folder' do
      with_mailbox(messages: false) do |mailbox|
        [{ query: 'files' }, { folder: 'inbox' }, { folder: 'trash' }, { folder: 'Nope' }].each do |search|
          assert_raises(ThunderbirdDesktop::EmptyIndex, search.inspect) { mailbox.search(limit: 9, **search) }
        end
        assert_equal [:inbox, :trash, nil, nil], mailbox.folders.map(&:role)
      end
    end
  end

  # Each wait is most of a second, and logs a warning.
  it 'waits for a busy Thunderbird once per search, not once per query' do
    log = StringIO.new
    logger = ThunderbirdDesktop.logger
    with_mailbox do |mailbox, dir|
      mailbox.search(limit: 1)
      index = File.join(dir, 'global-messages-db.sqlite')
      SQLite3::Database.new(index) { |db| db.execute('UPDATE messages SET date = date + 1') }
      File.write("#{index}-journal", '')
      ThunderbirdDesktop.logger = Logger.new(log)
      assert_empty mailbox.search(query: 'zzznope', folder: 'inbox', limit: 9).hits
      assert_equal 1, log.string.scan('no settled snapshot').size
    end
  ensure
    ThunderbirdDesktop.logger = logger
  end

  describe '#attachment' do
    it 'decodes one, by its number in the listing' do
      with_mailbox do |mailbox|
        assert_equal ThunderbirdDesktop::Attachment.new(handle: '1', name: 'notes.txt', content_type: 'text/plain',
                                                        bytes: "line one\ncafé two"),
                     mailbox.attachment('att@x', '1')
        assert_nil mailbox.attachment('nope@x', '1')
      end
    end

    # @param from [String] a part of the stored message, replaced by +to+.
    # @return [String] the first attachment's bytes, or those of +handle+.
    def bytes_with(from, to, handle: '1')
      stored = stored_message.sub(from) { to }
      refute_equal stored_message, stored
      with_mailbox(stored:) { |mailbox| return mailbox.attachment('att@x', handle).bytes }
    end

    it 'gives a mislabelled text in UTF-8, or as the sender wrote it, but never with characters lost' do
      charset = '; charset=iso-8859-1'
      latin1 = "line one\ncaf\xE9 two".b
      content = [latin1].pack('m0')
      utf8 = 'café, 10 €'
      ['', '; charset=us-ascii', '; charset=x-nope', '; charset=utf-7'].each do |label|
        assert_equal latin1, bytes_with(charset, label), label
        in_utf8 = "#{label}; name=\"notes.txt\"\r\nContent-Transfer-Encoding: base64\r\n\r\n#{[utf8].pack('m0')}"
        assert_equal utf8, bytes_with(/#{charset}(.*?)#{Regexp.escape(content)}/m, in_utf8), label
      end
      assert_equal latin1, bytes_with(charset, '; charset=utf-8')
    end

    it 'loses only the bytes that do not fit the charset, not the rest of the text' do
      { 'windows-1252' => ["K\xF6ln \x81 M\xFCnchen", "Köln \uFFFD München"],
        'shift_jis' => ["\x93\xFA\x96\x7B\x87\x40\x8C\xEA", "日本\uFFFD語"],
        'iso-2022-jp' => ["\e$BF|K\\-!8l\e(B", "日本\uFFFD語"] }.each do |charset, (raw, text)|
        part = "charset=#{charset}; name=\"notes.txt\"\r\n" \
               "Content-Transfer-Encoding: base64\r\n\r\n#{[raw.b].pack('m0')}"
        latin1 = Regexp.escape(["line one\ncaf\xE9 two".b].pack('m0'))
        assert_equal text, bytes_with(/charset=iso-8859-1(.*?)#{latin1}/m, part), charset
      end
    end

    it 'says so of an encoding it does not know, in a forward too' do
      { '1' => ['Content-Transfer-Encoding: base64', 'Content-Transfer-Encoding: x-nope'],
        '4.1' => ['filename="references.txt"',
                  "filename=\"references.txt\"\r\nContent-Transfer-Encoding: x-nope"] }.each do |handle, (from, to)|
        error = assert_raises(ThunderbirdDesktop::UnreadableAttachment, handle) { bytes_with(from, to, handle:) }
        assert_equal [handle, :undecodable], [error.handle, error.reason]
      end
    end

    it 'says so of a forwarded mail nested too deep, and takes any depth outside one' do
      nested = (1..5000).map { "Content-Type: multipart/mixed; boundary=b#{_1}\r\n\r\n--b#{_1}\r\n" }.join
      forward = "Content-Type: message/rfc822\r\nContent-Transfer-Encoding: base64\r\n\r\n#{[nested].pack('m')}"
      stored = "From - x\r\nMessage-ID: <att@x>\r\nContent-Type: multipart/mixed; boundary=B\r\n\r\n" \
               "#{["\r\nx\r\n", nested, "\r\nx\r\n", "\r\nx\r\n", forward].map { "--B\r\n#{_1}" }.join}--B--\r\n"
      with_mailbox(stored:) do |mailbox|
        error = assert_raises(ThunderbirdDesktop::UnreadableAttachment) { mailbox.attachment('att@x', '4.1') }
        assert_equal ['4', :too_deep], [error.handle, error.reason]
        assert_operator mailbox.attachment('att@x', '1').bytes.bytesize, :>, 100_000
      end
    end

    it 'gives a multipart whole where the index lists an attachment' do
      part = "Content-Type: multipart/mixed; boundary=\"D\"\r\n\r\n--D\r\nContent-Type: text/plain\r\n\r\nHi\r\n--D--"
      invite = "Content-Type: application/ics; name=\"invite.ics\"\r\n\r\nBEGIN:VCALENDAR"
      assert_includes bytes_with(invite, part, handle: '6'), "Hi\n--D--"
    end

    it 'walks into a forwarded mail, and one a forward deeper' do
      with_mailbox do |mailbox|
        forward = mailbox.attachment('att@x', '4')
        assert_equal 'Hakemus', ThunderbirdDesktop::ForwardedMail.parse(forward.bytes).mail.subject
        assert_equal(['4.1', 'references.txt', 'Ask Mira at Lumo.'],
                     mailbox.attachment('att@x', '4.1').then { [_1.handle, _1.name, _1.bytes.strip] })
        assert_equal(['4.2.1', 'portfolio.txt', 'Two shop sites.'],
                     mailbox.attachment('att@x', '4.2.1').then { [_1.handle, _1.name, _1.bytes.strip] })
      end
    end

    it 'says why a listed one is not there to read' do
      with_mailbox do |mailbox|
        { '2' => :encrypted, '3' => :detached, '5' => :online, '4.2.2' => :encrypted }.each do |handle, reason|
          error = assert_raises(ThunderbirdDesktop::UnreadableAttachment, handle) { mailbox.attachment('att@x', handle) }
          assert_equal [handle, reason], [error.handle, error.reason]
          assert error.message.start_with?("attachment #{handle} "), error.message
        end
      end
    end

    it 'answers a wrong number with those there are' do
      with_mailbox do |mailbox|
        missing = ->(handle, id: 'att@x') { assert_raises(ThunderbirdDesktop::NoSuchAttachment) { mailbox.attachment(id, handle) } }
        error = missing.call('9')
        assert_nil error.within
        assert_equal infos.map(&:first), error.attachments.map(&:name)
        error = missing.call('4.9')
        assert_equal '4', error.within
        assert_equal %w[references.txt Earlier.eml], error.attachments.map(&:name)
        ['9' * 20, "4.#{'9' * 20}"].each { missing.call(_1) }
        error = missing.call('1.1')
        assert_equal ['1', []], [error.within, error.attachments]
        assert_match(/attachment 1 is not a forwarded email/, error.message)
        assert_match(/has no attachments/, missing.call('1', id: 'bare@x').message)
        ['first', '0', '1.', '1.0', "1\n", ''].each do |handle|
          assert_raises(ArgumentError, handle) { mailbox.attachment('att@x', handle) }
        end
      end
    end

    it 'says so when the message has no copy to read it from' do
      with_mailbox do |mailbox|
        assert_raises(ThunderbirdDesktop::NotDownloaded) { mailbox.attachment('hdr@x', '1') }
        assert_raises(ThunderbirdDesktop::NoMessageId) { mailbox.attachment('gloda:2', '1') }
        error = assert_raises(ThunderbirdDesktop::NotStored) { mailbox.attachment('att@x', '7') }
        assert_match(/doesn't match/, error.message)
      end
      with_mailbox(stored: nil) do |mailbox|
        assert_raises(ThunderbirdDesktop::NotStored) { mailbox.attachment('att@x', '1') }
      end
    end
  end

  it 'works out a reply to a message' do
    with_mailbox do |mailbox|
      assert_equal ['a@example.com'], mailbox.reply_to('att@x').to
      assert_nil mailbox.reply_to('nope@x')
    end
  end
end
