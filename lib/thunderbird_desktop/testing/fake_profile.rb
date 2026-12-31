# frozen_string_literal: true

require 'fileutils'
require 'json'
require 'mail'
require 'sqlite3'

module ThunderbirdDesktop
  # For the tests of a program that uses this gem.
  module Testing
    # A small Thunderbird profile, for the tests of a program that uses this gem.
    # The real {Reader} opens it, so it searches, sorts and fails as it does on a
    # real one; no Thunderbird is needed:
    #
    #   Dir.mktmpdir do |dir|
    #     profile = ThunderbirdDesktop::Testing::FakeProfile.create("#{dir}/profile") do |fake|
    #       fake.mail(from: 'Mira <mira@lumo.example>', subject: 'Invoice 4471', body: 'It is attached.',
    #                 attachments: { 'invoice.pdf' => '%PDF-1.7' })
    #       fake.event(title: 'Standup', start: Time.new(2026, 11, 26, 10), repeats: 'FREQ=WEEKLY')
    #     end
    #     reader = ThunderbirdDesktop.open(profile:, cache_dir: "#{dir}/cache")
    #     reader.mail.search(query: 'invoice', limit: 5).hits.map(&:subject)  # => ["Invoice 4471"]
    #     reader.close
    #   end
    #
    # It has one IMAP account, {ADDRESS}, with an Inbox, a Sent and a Trash folder.
    # As in a real one, mail in Trash or Junk isn't found until {#folder} says so,
    # and a search with no mail in the index raises {EmptyIndex}.
    #
    # What is added while a reader is open is seen by its next query, as when a mail
    # arrives. Keep the fake for that:
    #
    #   fake = FakeProfile.new(dir)
    #   reader = ThunderbirdDesktop.open(profile: fake.profile, cache_dir:)
    #   fake.mail(from: 'mira@lumo.example', subject: 'Lunch?')
    #
    # == Implementation details
    #
    # It writes what +design/thunderbird.md+ says Thunderbird does, its oddities
    # included, but only the tables and columns this gem reads; the live specs
    # check that a real profile has each of them.
    class FakeProfile
      # @return [String] the user's own address.
      ADDRESS = 'me@example.com'

      # @return [String] the user, as a mail names them.
      USER = "Me <#{ADDRESS}>".freeze

      # @return [String] the account's IMAP server.
      HOST = 'imap.example.com'

      # @return [Time] the first mail's date unless told; each later one's is a minute later.
      FIRST_DATE = Time.utc(2026, 1, 1, 12)

      # @return [Hash{String => Integer}] +indexingPriority+ by folder; any other has 20.
      PRIORITIES = { 'INBOX' => 50, 'Sent' => Contacts::SENT_PRIORITY, 'Trash' => Gloda::Mail::NEVER_INDEXED,
                     'Junk' => Gloda::Mail::NEVER_INDEXED }.freeze

      # @return [Integer] the +attachmentInfos+ attribute's id.
      ATTACHMENT_INFOS = 51

      # @return [Hash{String => Integer}] the ids of the attributes that hold a mail's people.
      PEOPLE = { 'from' => 43, 'to' => 44, 'cc' => 45, 'bcc' => 46, 'involves' => 52, 'recipients' => 53,
                 'mailing-list' => 56 }.freeze

      # @return [String] the index's tables, as far as the gem reads them.
      GLODA_SCHEMA = <<~SQL.freeze
        PRAGMA user_version = 30;
        CREATE TABLE messagesText_content(docid INTEGER PRIMARY KEY, c0body, c1subject, c2attachmentNames, c3author, c4recipients);
        CREATE TABLE messages(id INTEGER PRIMARY KEY, folderID INTEGER, date INTEGER, headerMessageID TEXT, deleted INTEGER, jsonAttributes TEXT);
        CREATE TABLE folderLocations(id INTEGER PRIMARY KEY, folderURI TEXT, name TEXT, indexingPriority INTEGER);
        CREATE TABLE attributeDefinitions(id INTEGER PRIMARY KEY, extensionName TEXT, name TEXT);
        INSERT INTO attributeDefinitions VALUES (#{ATTACHMENT_INFOS}, 'built-in', 'attachmentInfos'), #{PEOPLE.map { |name, id| "(#{id}, 'built-in', '#{name}')" }.join(', ')};
        CREATE TABLE contacts(id INTEGER PRIMARY KEY, name TEXT);
        CREATE TABLE identities(id INTEGER PRIMARY KEY, contactID INTEGER, kind TEXT, value TEXT UNIQUE);
        CREATE TABLE messageAttributes(messageID INTEGER, attributeID INTEGER, value NUMERIC);
        CREATE INDEX attribQuery ON messageAttributes(attributeID, value, messageID);
      SQL

      # @return [String] a calendar store's tables, as far as the gem reads them.
      CALENDAR_SCHEMA = <<~SQL
        CREATE TABLE cal_calendar_schema_version(version INTEGER);
        INSERT INTO cal_calendar_schema_version VALUES (23);
        CREATE TABLE cal_events(cal_id TEXT, id TEXT, title TEXT, event_start INTEGER, event_end INTEGER,
          event_start_tz TEXT, event_end_tz TEXT, flags INTEGER, ical_status TEXT, recurrence_id INTEGER);
        CREATE TABLE cal_properties(cal_id TEXT, item_id TEXT, recurrence_id INTEGER, key TEXT, value BLOB);
        CREATE TABLE cal_attendees(cal_id TEXT, item_id TEXT, recurrence_id INTEGER, icalString TEXT);
        CREATE TABLE cal_recurrence(cal_id TEXT, item_id TEXT, icalString TEXT);
      SQL

      # @return [String] an address book's table, as far as the gem reads it.
      BOOK_SCHEMA = 'PRAGMA user_version = 4; CREATE TABLE properties(card TEXT, name TEXT, value TEXT);'

      # @return [String] the id of the calendar that {#event} adds to.
      CALENDAR = 'fake-calendar'

      # @return [String] its name, which a new profile's one has in English.
      CALENDAR_NAME = 'Home'

      # @return [Hash{Symbol => Hash{String => String}}] by {Calendar::Unsearched#reason}, the
      #   prefs Thunderbird writes for it; the strings are its own, where a user's choice is +true+.
      UNSEARCHED = { not_stored: {}, switched_off: { 'disabled' => 'true', 'auto-enabled' => 'true' } }.freeze
      private_constant :UNSEARCHED

      # @return [Profile] what {ThunderbirdDesktop.open} and {Drafts} take.
      attr_reader :profile

      # @param dir [String] a folder that is empty or not there yet.
      # @yieldparam fake [FakeProfile] to add mail, events and contacts to.
      # @yieldreturn [void]
      # @return [Profile]
      def self.create(dir)
        fake = new(dir)
        yield fake
        fake.profile
      end

      # @param dir [String] a folder that is empty or not there yet.
      # @return [FakeProfile]
      def initialize(dir)
        dir = File.expand_path(dir)
        @profile = Profile.new(dir:, variant: :override)
        @searched = {}
        @mails = 0
        @events = 0
        @unsearched = 0
        @contacts = 0
        @books = AddressBooks::BUILT_IN.values.to_h { |book| book.values_at('description', 'filename') }
        @cards = {}
        FileUtils.mkdir_p(@profile.calendar_dir)
        write_settings
        on(@profile.gloda_path) { |db| db.execute_batch(GLODA_SCHEMA) }
        on(@profile.calendar_local_db) { |db| db.execute_batch(CALENDAR_SCHEMA) }
        %w[Inbox Sent Trash].each { |name| folder(name) }
      end

      # Adds a folder without mail, or sets whether an existing one is searched;
      # {#mail} adds the folder it needs by itself.
      #
      #   fake.folder('Trash', searched: true)  # before its mail, which is indexed as it is added
      #
      # @param name [String] parents included, e.g. +"Work/Old"+.
      # @param searched [Boolean, nil] +nil+ is Thunderbird's own default: all but
      #   +Trash+ and +Junk+.
      # @return [void]
      def folder(name, searched: nil)
        path = server_path(name)
        priority = PRIORITIES.fetch(path, 20)
        priority = priority.positive? ? priority : 20 if searched
        priority = Gloda::Mail::NEVER_INDEXED if searched == false
        uri = folder_uri(path)
        on(@profile.gloda_path) do |db|
          if @searched.key?(path)
            db.execute('UPDATE folderLocations SET indexingPriority = ? WHERE folderURI = ?', [priority, uri])
          else
            db.execute('INSERT INTO folderLocations(folderURI, name, indexingPriority) VALUES (?,?,?)',
                       [uri, name.split('/').last, priority])
          end
        end
        @searched[path] = priority.positive?
      end

      # Adds a mail.
      #
      #   fake.mail(from: 'Mira <mira@lumo.example>', subject: 'Terms', attachments: { 'terms.pdf' => bytes })
      #   fake.mail(from: FakeProfile::USER, to: ['jon@acme.example'], subject: 'Hi', folder: 'Sent')
      #   fake.mail(from: 'x@y.example', subject: 'Big one', downloaded: false)  # Attachments raise NotDownloaded
      #
      # @param from [String] an address, or +"Name <address>"+, as in +to+, +cc+ and +reply_to+.
      # @param subject [String]
      # @param body [String] plain text.
      # @param to [Array<String>]
      # @param cc [Array<String>]
      # @param reply_to [String, nil]
      # @param date [Time, nil] +nil+ is a minute after the previous mail's default, from {FIRST_DATE}.
      # @param folder [String] parents included, e.g. +"Work/Old"+.
      # @param attachments [Hash{String => String}] file name => content. The name's
      #   extension decides the type: an +.eml+ is a forwarded mail.
      # @param downloaded [Boolean] +false+ when Thunderbird has only its headers.
      # @param id [String, nil] its +Message-ID+ without the angle brackets. Give two
      #   the same for one mail in two folders, as Gmail's labels do.
      # @param references [Array<String>] the ids of the mails before it in its thread, oldest first.
      # @param list [String, nil] the address of the mailing list it came through, for its +List-Post+.
      # @return [String] what {Mailbox#read} takes.
      def mail(from:, subject:, body: '', to: [USER], cc: [], reply_to: nil, date: nil, folder: 'Inbox',
               attachments: {}, downloaded: true, id: nil, references: [], list: nil)
        date ||= FIRST_DATE + (60 * @mails)
        @mails += 1
        id ||= "mail-#{@mails}@fake.example"
        path = server_path(folder)
        folder(folder) unless @searched.key?(path)
        if downloaded
          store(path, date, eml(from:, to:, cc:, reply_to:, subject:, date:, id:, references:, body:, attachments:,
                                list:))
        end
        return id unless @searched[path]

        index(path, id, date, downloaded ? attachments : nil,
              body: (cut(body) if downloaded), subject:, author: from, to:, cc:, list: (list if downloaded))
        id
      end

      # Adds somebody to an address book, with or without mail. Before their first mail, or that has
      # no card's name in the index, as in a real one:
      #
      #   fake.contact('Mira Koskinen', ['mira@lumo.example', 'mk@home.example'], nickname: 'Grandma')
      #   fake.contact('Dev', ['dev@lists.example'], book: 'Collected Addresses')
      #   fake.contact('Jon Snow', ['jon@acme.example'], book: 'Work')  # makes that book
      #   reader.contacts.search(query: 'grandma', limit: 5).hits.map(&:address)
      #   # => ["mira@lumo.example", "mk@home.example"]
      #
      # @param name [String] the display name; the last word is the last name.
      # @param addresses [Array<String>]
      # @param nickname [String, nil]
      # @param book [String] its name; the two that every profile has are named as in English.
      # @return [void]
      def contact(name, addresses, nickname: nil, book: 'Personal Address Book')
        @books[book] ||= new_book(book)
        path = File.join(@profile.dir, @books[book])
        on(path) { |db| db.execute_batch(BOOK_SCHEMA) } unless File.exist?(path)
        first, _, last = name.rpartition(' ')
        properties = { 'DisplayName' => name, 'FirstName' => first, 'LastName' => last, 'NickName' => nickname,
                       'PrimaryEmail' => addresses[0], 'SecondEmail' => addresses[1] }
        lines = [['FN', name], ['N', "#{last};#{first};;;"], ['NICKNAME', nickname], *addresses.map { ['EMAIL', _1] }]
        lines = lines.map { |key, value| "#{key}:#{value.to_s.gsub("\n", '\n')}".scan(/.{1,60}/).join("\r\n ") }
        properties['_vCard'] = ['BEGIN:VCARD', 'VERSION:4.0', *lines, 'END:VCARD', ''].join("\r\n")
        id = "contact-#{@contacts += 1}"
        on(path) do |db|
          properties.reject { |_, value| value.to_s.empty? }
                    .each { |row| db.execute('INSERT INTO properties VALUES (?,?,?)', [id, *row]) }
        end
        addresses.each { |address| @cards[address.downcase] ||= name }
      end

      # Adds an event to the calendar, taking what {Drafts#event} takes and more:
      #
      #   fake.event(title: 'Standup', start: Time.new(2026, 11, 26, 10), repeats: 'FREQ=WEEKLY;COUNT=8',
      #              tz: 'Europe/Helsinki', attendees: ['Mira <mira@lumo.example>'])
      #   fake.event(title: 'Review', start: Time.new(2026, 11, 27, 10), organizer: 'Ann <ann@acme.example>',
      #              attendees: ['Mira <mira@lumo.example>',
      #                          { address: 'jon@acme.example', status: 'TENTATIVE', role: 'OPT-PARTICIPANT' }])
      #   fake.event(title: 'Offsite', start: Time.new(2026, 12, 1), finish: Time.new(2026, 12, 2), all_day: true)
      #
      # @param title [String]
      # @param start [Time] of an all-day event, its first day.
      # @param finish [Time, nil] of an all-day event, its last day; +nil+ is an
      #   hour after +start+, or that one day.
      # @param all_day [Boolean]
      # @param location [String, nil]
      # @param description [String, nil]
      # @param attendees [Array<String, Hash{Symbol => String, nil}>] each an address or
      #   +"Name <address>"+, who has accepted and is required. Or a hash with that as its
      #   +:address+, and any of +:status+, +:role+ and +:cutype+, as {IcalLine::Attendee}
      #   gives them; a +status:+ of +nil+ is an attendee Thunderbird knows no reply of.
      # @param organizer [String, nil] an address or +"Name <address>"+, who comes first in
      #   {Calendar::Event#attendees}.
      # @param repeats [String, nil] an iCalendar +RRULE+.
      # @param tz [String] the zone the event is kept in, which decides when a
      #   repeated one is after a clock change.
      # @param id [String, nil] its UID.
      # @return [String] what {Calendar#read} takes, of which the UID is a part.
      def event(title:, start:, finish: nil, all_day: false, location: nil, description: nil, attendees: [],
                organizer: nil, repeats: nil, tz: 'UTC', id: nil)
        @events += 1
        id ||= "event-#{@events}@fake.example"
        if all_day
          tz = 'floating'
          finish = midnight(finish || start) + 86_400
          start = midnight(start)
        end
        flags = (all_day ? Calendar::ALL_DAY_FLAG : 0) | (repeats ? Calendar::RECURRENCE_FLAG : 0)
        on(@profile.calendar_local_db) do |db|
          db.execute('INSERT INTO cal_events VALUES (?,?,?,?,?,?,?,?,?,NULL)',
                     [CALENDAR, id, title, prtime(start), prtime(finish || (start + 3600)), tz, tz, flags, 'CONFIRMED'])
          { 'LOCATION' => location, 'DESCRIPTION' => description }.compact.each do |key, value|
            db.execute('INSERT INTO cal_properties VALUES (?,?,NULL,?,?)', [CALENDAR, id, key, value])
          end
          people = attendees.map { _1.is_a?(Hash) ? attendee_line(**_1) : attendee_line(address: _1) }
          people << person_line('ORGANIZER', organizer) if organizer
          people.each { |line| db.execute('INSERT INTO cal_attendees VALUES (?,?,NULL,?)', [CALENDAR, id, line]) }
          db.execute('INSERT INTO cal_recurrence VALUES (?,?,?)', [CALENDAR, id, "RRULE:#{repeats}"]) if repeats
        end
        "#{CALENDAR}/#{id}"
      end

      # Adds a network calendar without Offline Support, or one that Thunderbird switched
      # off after a failed login. A search finds no events of either, and lists it:
      #
      #   fake.unsearched_calendar('Family')
      #   fake.unsearched_calendar('Work', reason: :switched_off)
      #   reader.calendar.unsearched_calendars.map(&:reason)  # => [:not_stored, :switched_off]
      #
      # @param name [String]
      # @param reason [Symbol] {Calendar::Unsearched#reason}.
      # @return [void]
      # @raise [ArgumentError] for a reason that isn't one of the two.
      def unsearched_calendar(name, reason: :not_stored)
        prefs = UNSEARCHED[reason] or raise ArgumentError, "no such reason: #{reason.inspect}"
        id = "unsearched-calendar-#{@unsearched += 1}"
        append_prefs({ 'name' => name, 'type' => 'caldav', 'uri' => "https://dav.example.com/#{id}/", **prefs }
                       .transform_keys { |pref| "calendar.registry.#{id}.#{pref}" })
      end

      private

      # @param name [String] a local address book's.
      # @return [String] its file.
      def new_book(name)
        file = "abook-#{@books.size - 1}.sqlite"
        append_prefs({ 'description' => name, 'dirType' => 101, 'filename' => file }
                       .transform_keys { |pref| "ldap_2.servers.book#{@books.size - 1}.#{pref}" })
        file
      end

      # Opened anew for each write: an open connection could hold a lock that the
      # reader's copy then has to wait for.
      #
      # @param path [String]
      # @yieldparam db [SQLite3::Database]
      # @yieldreturn [void]
      # @return [void]
      def on(path)
        SQLite3::Database.new(path) do |db|
          db.execute('PRAGMA synchronous = OFF') # a test's data needn't survive a power cut
          db.transaction { yield db }
        end
      end

      # The accounts, the search setting and the version, in Thunderbird's own files.
      #
      # @return [void]
      def write_settings
        prefs = { 'mailnews.database.global.indexer.enabled' => true,
                  'mail.accountmanager.accounts' => 'account1', 'mail.accountmanager.defaultaccount' => 'account1',
                  'mail.account.account1.server' => 'server1', 'mail.account.account1.identities' => 'id1',
                  'mail.identity.id1.fullName' => 'Me', 'mail.identity.id1.useremail' => ADDRESS,
                  'mail.identity.id1.fcc_folder' => folder_uri('Sent'),
                  'mail.server.server1.type' => 'imap', 'mail.server.server1.hostname' => HOST,
                  'mail.server.server1.userName' => ADDRESS, 'mail.server.server1.name' => ADDRESS,
                  'mail.server.server1.directory-rel' => "[ProfD]ImapMail/#{HOST}",
                  "calendar.registry.#{CALENDAR}.name" => CALENDAR_NAME,
                  "calendar.registry.#{CALENDAR}.type" => 'storage',
                  "calendar.registry.#{CALENDAR}.uri" => 'moz-storage-calendar://' }
        append_prefs(prefs)
        File.write(File.join(@profile.dir, 'compatibility.ini'), "[Compatibility]\nLastVersion=162.0_0/0\n")
      end

      # @param prefs [Hash{String => Object}]
      # @return [void]
      def append_prefs(prefs)
        lines = prefs.map { |name, value| "user_pref(#{JSON.generate(name)}, #{JSON.generate(value)});\n" }
        File.write(@profile.prefs_path, lines.join, mode: 'a')
      end

      # @param name [String]
      # @return [String] as an IMAP server spells it: +INBOX+ in capitals, and all
      #   but ASCII in modified UTF-7 (RFC 3501, 5.1.3).
      def server_path(name)
        name.sub(%r{\Ainbox(?=/|\z)}i, 'INBOX').gsub('&', '&-').gsub(/[^\x20-\x7e]+/) do |text|
          "&#{[text.encode(Encoding::UTF_16BE)].pack('m0').delete('=').tr('/', ',')}-"
        end
      end

      # @param path [String] from {#server_path}.
      # @return [String]
      def folder_uri(path) = "imap://#{ADDRESS.sub('@', '%40')}@#{HOST}/#{path.gsub('%', '%25')}"

      # Appends the mail to its folder's mbox.
      #
      # @param path [String] from {#server_path}.
      # @param date [Time]
      # @param eml [String]
      # @return [void]
      def store(path, date, eml)
        *parents, leaf = path.split('/')
        dir = File.join(@profile.dir, 'ImapMail', HOST, *parents.map { "#{_1}.sbd" })
        FileUtils.mkdir_p(dir)
        separator = "From - #{date.getutc.ctime}\r\nX-Mozilla-Status: 0001\r\n"
        File.binwrite(File.join(dir, leaf), "#{separator}#{eml}\r\n", mode: 'ab')
      end

      # Every part is base64, so no line of it can be taken for an mbox separator or
      # a boundary, and no value for a header.
      #
      # @param from [String] this and the rest as {#mail}.
      # @param to [Array<String>]
      # @param cc [Array<String>]
      # @param reply_to [String, nil]
      # @param subject [String]
      # @param date [Time]
      # @param id [String]
      # @param references [Array<String>]
      # @param body [String]
      # @param attachments [Hash{String => String}]
      # @param list [String, nil]
      # @return [String] the mail's source, with CRLF line ends.
      def eml(from:, to:, cc:, reply_to:, subject:, date:, id:, references:, body:, attachments:, list:)
        header = ::Mail.new
        { 'From' => from, 'To' => to.join(', '), 'Cc' => cc.join(', '), 'Reply-To' => reply_to, 'Subject' => subject,
          'List-Post' => list && "<mailto:#{list}>" }
          .each { |name, value| header[name] = value.gsub(/[[:cntrl:]]/, ' ') unless value.to_s.empty? }
        header.date = date
        header.message_id = "<#{id}>"
        header.references = references.map { "<#{_1}>" } unless references.empty?
        text = part('text/plain; charset=UTF-8', body)
        return "#{header.header.encoded}MIME-Version: 1.0\r\n#{text}" if attachments.empty?

        parts = attachments.map do |name, bytes|
          file = "=?UTF-8?B?#{[name].pack('m0')}?="
          part("#{type_of(name)}; name=\"#{file}\"\r\nContent-Disposition: attachment; filename=\"#{file}\"", bytes)
        end
        "#{header.header.encoded}MIME-Version: 1.0\r\nContent-Type: multipart/mixed; boundary=\"=_fake\"\r\n\r\n" \
          "#{[text, *parts].map { |part| "--=_fake\r\n#{part}" }.join}--=_fake--\r\n"
      end

      # @param content_type [String] the +Content-Type+, and the headers after it.
      # @param content [String]
      # @return [String]
      def part(content_type, content)
        base64 = [content].pack('m').gsub("\n", "\r\n")
        "Content-Type: #{content_type}\r\nContent-Transfer-Encoding: base64\r\n\r\n#{base64}\r\n"
      end

      # @param name [String] a file's.
      # @return [String]
      def type_of(name) = MiniMime.lookup_by_filename(name)&.content_type || 'application/octet-stream'

      # @param path [String] from {#server_path}.
      # @param id [String]
      # @param date [Time]
      # @param attachments [Hash{String => String}, nil] +nil+ for a mail that isn't downloaded.
      # @param body [String, nil]
      # @param subject [String]
      # @param author [String]
      # @param to [Array<String>]
      # @param cc [Array<String>]
      # @param list [String, nil]
      # @return [void]
      def index(path, id, date, attachments, body:, subject:, author:, to:, cc:, list:)
        infos = attachments.to_h.each_with_index.map do |(name, bytes), i|
          type = type_of(name)
          [name, type, type == 'message/rfc822' ? 0 : bytes.bytesize, "1.#{i + 2}", nil, false]
        end
        # A forwarded mail's own name isn't among the searched ones.
        names = infos.filter_map { |name, type| name unless type == 'message/rfc822' }.join("\n") if attachments
        on(@profile.gloda_path) do |db|
          from, *receivers, lists = [[author], to, cc, [list].compact].map { |people| identities(db, people) }
          added = receivers.flatten.uniq - from
          author_text = [author, *(card_name(db, from.first) unless author.include?(ADDRESS))].join(' ')
          to_text = [to.join(', '), *added.map { |id| card_name(db, id) }].join(' ')
          people = { 'from' => from.first, 'to' => receivers[0], 'cc' => receivers[1], 'bcc' => [],
                     'involves' => from + added, 'recipients' => added,
                     'mailing-list' => (lists if list) }.compact.transform_keys(PEOPLE)
          json = JSON.generate(attachments ? { **people, ATTACHMENT_INFOS => infos } : people)
          db.execute(<<~SQL, [prtime(date), id, json, folder_uri(path)])
            INSERT INTO messages(folderID, date, headerMessageID, deleted, jsonAttributes)
            SELECT id, ?, ?, 0, ? FROM folderLocations WHERE folderURI = ?
          SQL
          db.execute('INSERT INTO messagesText_content VALUES (?,?,?,?,?,?)',
                     [message = db.last_insert_row_id, body, subject.sub(/\A(?:Re:\s*)+/i, ''), names, author_text,
                      to_text])
          { 'involves' => from + added, 'mailing-list' => lists }.each do |name, ids|
            ids.each { |id| db.execute('INSERT INTO messageAttributes VALUES (?,?,?)', [message, PEOPLE[name], id]) }
          end
        end
      end

      # @param db [SQLite3::Database]
      # @param id [Integer] of Gloda's row for somebody.
      # @return [String] what Gloda adds to a mail's text for them.
      def card_name(db, id)
        @cards.fetch(db.get_first_value('SELECT value FROM identities WHERE id = ?', [id]), 'undefined')
      end

      # @param db [SQLite3::Database]
      # @param people [Array<String>] a header's.
      # @return [Array<Integer>] their ids, in Gloda's order: those it knew already come first.
      def identities(db, people)
        newest = db.get_first_value('SELECT coalesce(max(id), 0) FROM identities')
        people.map { |person| identity(db, person) }.partition { |id| id <= newest }.flatten
      end

      # @param db [SQLite3::Database]
      # @param person [String]
      # @return [Integer] the id of Gloda's row for their address, which keeps the name on their card or the
      #   first one it had.
      def identity(db, person)
        name, address = person.match(/\A(.*)<([^<>]*)>\s*\z/m)&.captures || ['', person]
        address = address.strip.downcase
        known = db.get_first_value('SELECT id FROM identities WHERE value = ?', [address])
        return known if known

        name = @cards.fetch(address, name).delete('"').strip
        db.execute('INSERT INTO contacts(name) VALUES (?)', [name.empty? ? address : name])
        db.execute("INSERT INTO identities(contactID, kind, value) VALUES (?, 'email', ?)",
                   [db.last_insert_row_id, address])
        db.last_insert_row_id
      end

      # @param body [String]
      # @return [String] as much of it as Gloda keeps.
      def cut(body)
        Utf8.of(body).encode(Encoding::UTF_16LE).byteslice(0, Gloda::PART_CAP * 2)
            .encode(Encoding::UTF_8, invalid: :replace, replace: '')
      end

      # @param address [String] this and the rest as in {#event}.
      # @param status [String, nil]
      # @param role [String, nil]
      # @param cutype [String, nil]
      # @return [String] an iCalendar line.
      def attendee_line(address:, status: 'ACCEPTED', role: 'REQ-PARTICIPANT', cutype: nil)
        person_line('ATTENDEE', address, 'PARTSTAT' => status, 'ROLE' => role, 'CUTYPE' => cutype)
      end

      # @param property [String] +ATTENDEE+ or +ORGANIZER+.
      # @param person [String] an address or +"Name <address>"+.
      # @param params [Hash{String => String, nil}] those that are +nil+ are left out.
      # @return [String] an iCalendar line.
      def person_line(property, person, params = {})
        address = ::Mail::Address.new(person)
        name = address.display_name&.delete('"')
        params = { 'CN' => name && %("#{name}"), **params }.compact.map { |key, value| ";#{key}=#{value}" }
        "#{property}#{params.join}:mailto:#{address.address}"
      end

      # @param time [Time]
      # @return [Time] the midnight its day starts with, labelled UTC.
      def midnight(time) = Time.utc(time.year, time.month, time.day)

      # @param time [Time]
      # @return [Integer] in Thunderbird's microseconds.
      def prtime(time) = time.to_i * 1_000_000
    end
  end
end
