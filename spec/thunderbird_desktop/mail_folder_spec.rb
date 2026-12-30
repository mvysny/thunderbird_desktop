# frozen_string_literal: true

require 'tmpdir'
require 'sqlite3'

# The folderLocations rows follow what Thunderbird 162 wrote in German, for a
# server with English folder names and one with German ones.
describe ThunderbirdDesktop::MailFolder do
  NOVAK = 'imap://alex%40novak.example@127.0.0.1'
  KOTIPOSTI = 'imap://alex.novak%40kotiposti.example@127.0.0.1'

  ROWS = [
    # id, folderURI, name, indexingPriority
    [1, "#{NOVAK}/INBOX", 'Posteingang', 50],
    [2, "#{KOTIPOSTI}/INBOX", 'Posteingang', 50],
    [3, "#{NOVAK}/Sent", 'Sent', 60],
    [4, "#{NOVAK}/Trash", 'Papierkorb', -1],
    [5, "#{NOVAK}/INBOX/Sub", 'Sub', 20],
    # Renamed since it was indexed: the old row got the new URI, not the name.
    [6, "#{NOVAK}/Clients", 'Projects', 20],
    [7, "#{NOVAK}/Clients", 'Clients', 20],
    # Indexed before Thunderbird had decoded the name.
    [8, "#{NOVAK}/&ANoBDQ-ty", '&ANoBDQ-ty', 20],
    [9, "#{KOTIPOSTI}/Gesendet", 'Gesendet', 60],
    [10, "#{KOTIPOSTI}/Papierkorb", 'Papierkorb', -1],
    [11, 'mailbox://nobody@Local%20Folders/Unsent%20Messages', 'Postausgang', -1]
  ].freeze

  # Yields the mail backend and the profile; every folder but the last holds
  # one mail, <m1@x> in folder 1 and so on.
  def with_mailbox(messages: 1..10, rows: ROWS, prefs: '')
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'global-messages-db.sqlite')
      db = SQLite3::Database.new(path)
      db.execute_batch(<<~SQL)
        CREATE TABLE messagesText_content(docid INTEGER PRIMARY KEY, c0body, c1subject, c2attachmentNames, c3author, c4recipients);
        CREATE TABLE messages(id INTEGER PRIMARY KEY, folderID INTEGER, date INTEGER, headerMessageID TEXT, deleted INTEGER, jsonAttributes TEXT);
        CREATE TABLE folderLocations(id INTEGER PRIMARY KEY, folderURI TEXT, dirtyStatus INTEGER, name TEXT, indexingPriority INTEGER);
        CREATE TABLE attributeDefinitions(id INTEGER PRIMARY KEY, attributeType INTEGER, extensionName TEXT, name TEXT, parameter BLOB);
      SQL
      rows.each do |id, uri, name, priority|
        db.execute('INSERT INTO folderLocations VALUES (?,?,0,?,?)', [id, uri, name, priority])
        next if priority == -1 || !messages.include?(id)

        db.execute('INSERT INTO messagesText_content VALUES (?,?,?,?,?,?)',
                   [id, 'Hello', "Mail #{id}", '', 'Bob <b@x>', 'me@x'])
        db.execute('INSERT INTO messages VALUES (?,?,?,?,0,NULL)', [id, id, 1_600_000_000_000_000 + id, "m#{id}@x"])
      end
      db.close
      File.write(File.join(dir, 'prefs.js'), <<~JS)
        user_pref("mail.server.server1.type", "imap");
        user_pref("mail.server.server1.hostname", "127.0.0.1");
        user_pref("mail.server.server1.userName", "alex@novak.example");
        user_pref("mail.server.server1.name", "Work");
        user_pref("mail.server.server1.trash_folder_name", "Trash");
        user_pref("mail.server.server2.type", "imap");
        user_pref("mail.server.server2.hostname", "127.0.0.1");
        user_pref("mail.server.server2.userName", "alex.novak@kotiposti.example");
        user_pref("mail.server.server2.trash_folder_name", "Papierkorb");
        #{prefs}
      JS
      gloda = ThunderbirdDesktop::Gloda.new(gloda_path: path, cache_dir: File.join(dir, 'cache'))
      yield ThunderbirdDesktop::Gloda::Mail.new(gloda:), ThunderbirdDesktop::Profile.new(dir:, variant: :override)
      gloda.close
    end
  end

  # @param changed [Hash{Integer => Integer}] folder id => its indexingPriority.
  def rows_with(changed) = ROWS.map { |id, uri, name, priority| [id, uri, name, changed.fetch(id, priority)] }

  # @return [Array<ThunderbirdDesktop::MailFolder>] the folders of {#with_mailbox}.
  def all(**)
    found = nil
    with_mailbox(**) { |backend, profile| found = described_class.all(backend:, profile:) }
    found
  end

  describe '.path_of' do
    it 'is the name on the server, decoded' do
      { "#{NOVAK}/INBOX/Sub" => 'INBOX/Sub',
        'imap://me%40x@imap.x/[Gmail]/All Mail' => '[Gmail]/All Mail',
        "#{NOVAK}/&ANoBDQ-ty" => 'Účty',
        "#{NOVAK}/R&-D" => 'R&D',
        # Not modified UTF-7, so left alone.
        "#{NOVAK}/R&D-team" => 'R&D-team',
        'mailbox://nobody@Local%20Folders/Unsent%20Messages' => 'Unsent Messages',
        'mailbox://nobody@Local%20Folders/&ANoBDQ-ty' => '&ANoBDQ-ty',
        # Not an escape, or not one of UTF-8, so left alone.
        "#{NOVAK}/Sale 50%" => 'Sale 50%',
        "#{NOVAK}/50% off%20now" => '50% off now',
        "#{NOVAK}/a%FFb" => 'a%FFb' }.each do |uri, path|
        assert_equal path, described_class.path_of(uri), uri
      end
      assert_nil described_class.path_of(nil)
    end
  end

  describe '.all' do
    # @return [Array<Array>] each folder as [account, path, also, messages, searched].
    def folders(**)
      all(**).map { [_1.account, _1.path, _1.also, _1.messages, _1.searched] }
    end

    it 'lists every folder under its account, with its other names' do
      assert_equal [
        ['Work', 'INBOX', ['Posteingang'], 1, true],
        ['Work', 'Sent', [], 1, true],
        ['Work', 'Trash', ['Papierkorb'], 0, false],
        ['Work', 'INBOX/Sub', [], 1, true],
        ['Work', 'Clients', ['Projects'], 2, true],
        ['Work', 'Účty', [], 1, true],
        ['alex.novak@kotiposti.example', 'INBOX', ['Posteingang'], 1, true],
        ['alex.novak@kotiposti.example', 'Gesendet', ['sent'], 1, true],
        ['alex.novak@kotiposti.example', 'Papierkorb', ['trash'], 0, false],
        ['nobody', 'Unsent Messages', ['Postausgang'], 0, false]
      ], folders
    end

    it "goes by a renamed folder's newer row" do
      { { 7 => -1 } => false, { 6 => -1 } => true }.each do |changed, searched|
        clients = folders(rows: rows_with(changed)).find { _1[1] == 'Clients' }
        assert_equal ['Work', 'Clients', ['Projects'], 1, searched], clients
      end
    end

    it 'knows a Sent folder out of the index by the account that files its mail there' do
      prefs = %(user_pref("mail.identity.id2.fcc_folder", "#{KOTIPOSTI}/Gesendet");)
      assert_includes folders(rows: rows_with(9 => -1), prefs:),
                      ['alex.novak@kotiposti.example', 'Gesendet', ['sent'], 0, false]
    end
  end

  it '#named? takes the path, its last part and the other names, in any case' do
    sub, clients, ucty = all.group_by(&:path).values_at('INBOX/Sub', 'Clients', 'Účty').map(&:first)
    ['INBOX/Sub', '/inbox/sub/', 'sub'].each { assert sub.named?(_1), _1 }
    refute sub.named?('INBOX')
    %w[clients Projects].each { assert clients.named?(_1), _1 }
    %W[ÚČTY U\u0301c\u030cty].each { assert ucty.named?(_1), _1 }
  end
end
