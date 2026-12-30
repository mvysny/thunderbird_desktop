# frozen_string_literal: true

require 'tmpdir'
require 'sqlite3'

describe ThunderbirdDesktop::Calendar do
  Calendar = ThunderbirdDesktop::Calendar

  E1 = Time.utc(2026, 5, 1, 7, 0, 0)      # timed, Helsinki
  E2 = Time.utc(2026, 6, 1, 0, 0, 0)      # all-day (flags bit 8), floating
  E3 = Time.utc(2026, 5, 15, 10, 0, 0)    # timed, UTC
  E4 = Time.utc(2026, 5, 8, 9, 0, 0)      # timed, recurring (flags bit 16)

  def make_calendar(dir, name = 'cache.sqlite')
    path = File.join(dir, name)
    db = SQLite3::Database.new(path)
    db.execute_batch(<<~SQL)
      CREATE TABLE cal_events(
        cal_id TEXT, id TEXT, title TEXT,
        event_start INTEGER, event_end INTEGER,
        event_start_tz TEXT, event_end_tz TEXT,
        flags INTEGER, ical_status TEXT, recurrence_id INTEGER);
      CREATE TABLE cal_properties(item_id TEXT, key TEXT, value BLOB, recurrence_id INTEGER, recurrence_id_tz TEXT, cal_id TEXT);
      CREATE TABLE cal_attendees(item_id TEXT, recurrence_id INTEGER, recurrence_id_tz TEXT, cal_id TEXT, icalString TEXT);
      CREATE TABLE cal_recurrence(item_id TEXT, cal_id TEXT, icalString TEXT);
    SQL
    ev = db.prepare('INSERT INTO cal_events VALUES (?,?,?,?,?,?,?,?,?,?)')
    ev.execute('c1', 'e1', 'Team standup', E1.to_i * 1_000_000, (E1.to_i + 1800) * 1_000_000,
               'Europe/Helsinki', 'Europe/Helsinki', 262, 'CONFIRMED', nil)
    ev.execute('c1', 'e2', 'Company Holiday', E2.to_i * 1_000_000, (E2.to_i + 86_400) * 1_000_000,
               'floating', 'floating', 8, 'CONFIRMED', nil)
    ev.execute('c1', 'e3', 'Lunch with Bob', E3.to_i * 1_000_000, (E3.to_i + 3600) * 1_000_000,
               'UTC', 'UTC', 262, 'CONFIRMED', nil)
    ev.execute('c1', 'e4', 'Weekly sync', E4.to_i * 1_000_000, (E4.to_i + 1800) * 1_000_000,
               'UTC', 'UTC', 278, 'CONFIRMED', nil) # 278 = 262 | 16 (HAS_RECURRENCE); master row
    ev.close
    db.execute("INSERT INTO cal_properties VALUES ('e1','LOCATION','Zoom room A',NULL,NULL,'c1')")
    db.execute("INSERT INTO cal_properties VALUES ('e1','DESCRIPTION','daily engineering standup',NULL,NULL,'c1')")
    # e1 attendees exercise the parser: an organizer (CN + EMAIL param), a
    # quoted CN with an interior comma, an OPT-PARTICIPANT, and a plain row
    # whose address lives only in the mailto: value (no CN/EMAIL param).
    att = db.prepare('INSERT INTO cal_attendees VALUES (?,NULL,NULL,?,?)')
    att.execute('e1', 'c1', 'ORGANIZER;CN=Ann Boss;EMAIL=ann@example.com:mailto:ann@example.com')
    att.execute('e1', 'c1',
                'ATTENDEE;CN="Vysny, Martin";PARTSTAT=ACCEPTED;ROLE=REQ-PARTICIPANT:mailto:martin@example.com')
    att.execute('e1', 'c1', 'ATTENDEE;PARTSTAT=TENTATIVE;ROLE=OPT-PARTICIPANT;CUTYPE=INDIVIDUAL:mailto:bob@example.com')
    att.close
    db.close
    path
  end

  # @return [String] the UID in a hit's id; every event here is in calendar c1.
  def bare(hit) = hit.id.delete_prefix('c1/')

  def with_calendar
    Dir.mktmpdir do |dir|
      cal = Calendar.new(calendar_dbs: [make_calendar(dir)], cache_dir: File.join(dir, 'cache'))
      begin
        yield cal, dir
      ensure
        cal.close
      end
    end
  end

  # One user's close must not strand a co-owner, so #close
  # only drops the connections and the next query reopens them.
  it 'reopens after a co-owner closes, rather than failing' do
    with_calendar do |cal|
      assert_equal 4, cal.event_count
      cal.close
      assert_equal 4, cal.event_count
      assert_equal 'Team standup', cal.read('c1/e1').title
    end
  end

  it 'counts cached events' do
    with_calendar { |cal| assert_equal 4, cal.event_count }
    Dir.mktmpdir do |dir|
      empty = Calendar.new(calendar_dbs: [], cache_dir: dir)
      assert_equal 0, empty.event_count
    end
  end

  it 'searches by title, description and location' do
    with_calendar do |cal|
      assert_equal(['e1'], cal.search(query: 'standup', limit: 10).hits.map { bare(_1) })
      assert_equal(['e1'], cal.search(query: 'engineering', limit: 10).hits.map { bare(_1) }) # DESCRIPTION
      assert_equal(['e1'], cal.search(query: 'Zoom', limit: 10).hits.map { bare(_1) })        # LOCATION
      assert_equal(['e3'], cal.search(query: 'Bob', limit: 10).hits.map { bare(_1) })
    end
  end

  it 'matches accent- and case-blind (folds diacritics on both sides)' do
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'cache.sqlite')
      db = SQLite3::Database.new(path)
      db.execute_batch(<<~SQL)
        CREATE TABLE cal_events(
          cal_id TEXT, id TEXT, title TEXT,
          event_start INTEGER, event_end INTEGER,
          event_start_tz TEXT, event_end_tz TEXT,
          flags INTEGER, ical_status TEXT, recurrence_id INTEGER);
        CREATE TABLE cal_properties(item_id TEXT, key TEXT, value BLOB, recurrence_id INTEGER, recurrence_id_tz TEXT, cal_id TEXT);
        CREATE TABLE cal_recurrence(item_id TEXT, cal_id TEXT, icalString TEXT);
        INSERT INTO cal_events VALUES
          ('c1','a1','Hammer Dröp on a boat',#{E3.to_i * 1_000_000},#{(E3.to_i + 3600) * 1_000_000},
           'UTC','UTC',262,'CONFIRMED',NULL);
        INSERT INTO cal_properties VALUES ('a1','LOCATION','Café Zürich',NULL,NULL,'c1');
      SQL
      db.close
      cal = Calendar.new(calendar_dbs: [path], cache_dir: File.join(dir, 'cache'))
      begin
        # the reported bug: accented title found by an un-accented query.
        assert_equal(['a1'], cal.search(query: 'Hammer Drop', limit: 10).hits.map { bare(_1) })
        # and the reverse: un-accented query text against an accented location.
        assert_equal(['a1'], cal.search(query: 'cafe zurich', limit: 10).hits.map { bare(_1) })
      ensure
        cal.close
      end
    end
  end

  it 'ORs query words (recall-first, like the mail path)' do
    with_calendar do |cal|
      # "engineering" is in the description, "standup" in the title — e1 matches both.
      assert_equal(['e1'], cal.search(query: 'engineering standup', limit: 10).hits.map { bare(_1) })
      # recall-first: a word matching nothing does NOT drop an event that
      # matched the other word (an AND would have returned nothing here —
      # that stricter behavior is exactly what made the model give up).
      assert_equal(['e1'], cal.search(query: 'standup missingword', limit: 10).hits.map { bare(_1) })
    end
  end

  it 'ranks an event matching more query words above one matching fewer (beats recency)' do
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'cache.sqlite')
      db = SQLite3::Database.new(path)
      # Fallback (OR) ranking: neither title has "kickoff meeting" *adjacent*,
      # so the phrase gate finds nothing and both events fall back to OR recall.
      # 'both' is the OLDER event but matches two words; 'one' is NEWER but
      # matches a single word. Score must win over recency ⇒ 'both' first.
      db.execute_batch(<<~SQL)
        CREATE TABLE cal_events(cal_id TEXT, id TEXT, title TEXT, event_start INTEGER, event_end INTEGER,
          event_start_tz TEXT, event_end_tz TEXT, flags INTEGER, ical_status TEXT, recurrence_id INTEGER);
        CREATE TABLE cal_properties(item_id TEXT, key TEXT, value BLOB, recurrence_id INTEGER, recurrence_id_tz TEXT, cal_id TEXT);
        CREATE TABLE cal_recurrence(item_id TEXT, cal_id TEXT, icalString TEXT);
        INSERT INTO cal_events VALUES
          ('c1','both','Kickoff for the big meeting',#{E1.to_i * 1_000_000},#{(E1.to_i + 3600) * 1_000_000},
           'UTC','UTC',262,'CONFIRMED',NULL),
          ('c1','one','Weekly meeting',#{E3.to_i * 1_000_000},#{(E3.to_i + 3600) * 1_000_000},
           'UTC','UTC',262,'CONFIRMED',NULL);
      SQL
      db.close
      cal = Calendar.new(calendar_dbs: [path], cache_dir: File.join(dir, 'c'))
      begin
        # 'kickoff' hits only 'both'; 'meeting' hits both events.
        assert_equal(%w[both one], cal.search(query: 'kickoff meeting', limit: 10).hits.map { bare(_1) })
      ensure
        cal.close
      end
    end
  end

  it 'prefers an adjacent-phrase match and suppresses single-common-word noise' do
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'cache.sqlite')
      db = SQLite3::Database.new(path)
      # The reported bug: query "hang around" flooded with events whose only
      # link is the common word "around" in a description. 'phrase' has the
      # words adjacent (in the title); 'noise' matches only "around" (in its
      # description). Once a phrase hit exists, the noise must be dropped.
      db.execute_batch(<<~SQL)
        CREATE TABLE cal_events(cal_id TEXT, id TEXT, title TEXT, event_start INTEGER, event_end INTEGER,
          event_start_tz TEXT, event_end_tz TEXT, flags INTEGER, ical_status TEXT, recurrence_id INTEGER);
        CREATE TABLE cal_properties(item_id TEXT, key TEXT, value BLOB, recurrence_id INTEGER, recurrence_id_tz TEXT, cal_id TEXT);
        CREATE TABLE cal_recurrence(item_id TEXT, cal_id TEXT, icalString TEXT);
        INSERT INTO cal_events VALUES
          ('c1','phrase','Hammer Dröp hang around',#{E1.to_i * 1_000_000},#{(E1.to_i + 3600) * 1_000_000},
           'UTC','UTC',262,'CONFIRMED',NULL),
          ('c1','noise','Quarterly Product Release',#{E3.to_i * 1_000_000},#{(E3.to_i + 3600) * 1_000_000},
           'UTC','UTC',262,'CONFIRMED',NULL);
        INSERT INTO cal_properties VALUES ('noise','DESCRIPTION','This time around we review the results',NULL,NULL,'c1');
      SQL
      db.close
      cal = Calendar.new(calendar_dbs: [path], cache_dir: File.join(dir, 'c'))
      begin
        # phrase-first: only the adjacent match survives.
        assert_equal(['phrase'], cal.search(query: 'hang around', limit: 10).hits.map { bare(_1) })
        # a scattered query (no adjacency anywhere) falls back to OR recall,
        # returning both — 'noise' (both words) ranked above 'phrase' (one word).
        assert_equal(%w[noise phrase], cal.search(query: 'around review', limit: 10).hits.map { bare(_1) })
      ensure
        cal.close
      end
    end
  end

  it 'folds a recurring series split across UID_R<datetime> masters into one hit' do
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'cache.sqlite')
      db = SQLite3::Database.new(path)
      # Google stores a "this-and-following" edit as a new master whose UID
      # carries an _R<ical-datetime> suffix. All are one logical series and
      # must fold to a single hit — not one per split (the 22-dupe bug).
      base = 'abc123@google.com'
      split = 'abc123_R20200227T113000@google.com'
      db.execute_batch(<<~SQL)
        CREATE TABLE cal_events(cal_id TEXT, id TEXT, title TEXT, event_start INTEGER, event_end INTEGER,
          event_start_tz TEXT, event_end_tz TEXT, flags INTEGER, ical_status TEXT, recurrence_id INTEGER);
        CREATE TABLE cal_properties(item_id TEXT, key TEXT, value BLOB, recurrence_id INTEGER, recurrence_id_tz TEXT, cal_id TEXT);
        CREATE TABLE cal_recurrence(item_id TEXT, cal_id TEXT, icalString TEXT);
        INSERT INTO cal_events VALUES
          ('c1','#{base}','Weekly hangout',#{E1.to_i * 1_000_000},#{(E1.to_i + 3600) * 1_000_000},
           'UTC','UTC',278,'CONFIRMED',NULL),
          ('c1','#{split}','Weekly hangout',#{E3.to_i * 1_000_000},#{(E3.to_i + 3600) * 1_000_000},
           'UTC','UTC',278,'CONFIRMED',NULL);
      SQL
      db.close
      cal = Calendar.new(calendar_dbs: [path], cache_dir: File.join(dir, 'c'))
      begin
        hits = cal.search(query: 'hangout', limit: 10).hits
        assert_equal 1, hits.size, 'the base + _R split fold into one series'
        assert hits.first.recurring
      ensure
        cal.close
      end
    end
  end

  it 'tells whether the limit cut something off' do
    with_calendar do |cal|
      all = cal.search(limit: 10)
      refute_predicate all, :more?
      refute_predicate cal.search(limit: all.hits.size), :more?
      cut = cal.search(limit: all.hits.size - 1)
      assert_equal [all.hits[...-1], true], [cut.hits, cut.more?]
    end
  end

  it 'tells that a series goes on past the limit' do
    Dir.mktmpdir do |dir|
      id = nil
      profile = ThunderbirdDesktop::Testing::FakeProfile.create(dir) do |fake|
        id = fake.event(title: 'Standup', start: Time.utc(2026, 1, 5, 9), repeats: 'FREQ=DAILY;COUNT=5')
      end
      cal = Calendar.new(calendar_dbs: profile.calendar_dbs, cache_dir: File.join(dir, 'c'))
      pages = [3, 5].map { |limit| cal.search(after: Time.utc(2026), limit:) }
      assert_equal([[[id] * 3, true], [[id] * 5, false]], pages.map { [_1.hits.map(&:id), _1.more?] })
      cal.close
    end
  end

  it 'decodes the all-day and recurrence flags and UTC instants' do
    with_calendar do |cal|
      all = cal.search(query: '', limit: 10).hits
      by_id = all.to_h { |h| [bare(h), h] }
      assert by_id['e2'].all_day, 'flags bit 8 → all-day'
      refute by_id['e1'].all_day
      assert by_id['e4'].recurring, 'flags bit 16 → recurring'
      refute by_id['e1'].recurring
      assert_equal E1, by_id['e1'].start
      assert_equal 'Europe/Helsinki', by_id['e1'].start_tz
      assert_equal 'floating', by_id['e2'].start_tz
    end
  end

  it 'filters by recurrence (recurring-only, single-only, or both)' do
    with_calendar do |cal|
      recurring = cal.search(query: '', limit: 10, recurring: true).hits.map { bare(_1) }
      assert_equal ['e4'], recurring
      single = cal.search(query: '', limit: 10, recurring: false).hits.map { bare(_1) }.sort
      assert_equal %w[e1 e2 e3], single
      both = cal.search(query: '', limit: 10, recurring: nil).hits.map { bare(_1) }.sort
      assert_equal %w[e1 e2 e3 e4], both
    end
  end

  it 'folds a recurring series (master + occurrence rows) into one hit' do
    # The reported bug: a recurring Google event is stored as a master row plus
    # one row per modified occurrence — all sharing the UID, each with its own
    # recurrence_id, and (crucially) NONE of the occurrence rows carry the
    # master's HAS_RECURRENCE flag. The old per-row SQL recurrence filter then
    # leaked every occurrence under recurrence:single and flooded plain search.
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'cache.sqlite')
      db = SQLite3::Database.new(path)
      db.execute_batch(<<~SQL)
        CREATE TABLE cal_events(cal_id TEXT, id TEXT, title TEXT, event_start INTEGER, event_end INTEGER,
          event_start_tz TEXT, event_end_tz TEXT, flags INTEGER, ical_status TEXT, recurrence_id INTEGER);
        CREATE TABLE cal_properties(item_id TEXT, key TEXT, value BLOB, recurrence_id INTEGER, recurrence_id_tz TEXT, cal_id TEXT);
        CREATE TABLE cal_recurrence(item_id TEXT, cal_id TEXT, icalString TEXT);
      SQL
      uid = 'series@google.com'
      master = Time.utc(2026, 2, 6, 11, 30, 0)
      ev = db.prepare('INSERT INTO cal_events VALUES (?,?,?,?,?,?,?,?,?,?)')
      # Master (recurrence_id NULL, flag 16); then 5 weekly occurrence rows
      # (recurrence_id set, flag 262 = no HAS_RECURRENCE bit).
      ev.execute('c1', uid, 'Weekly standup', master.to_i * 1_000_000, (master.to_i + 1800) * 1_000_000,
                 'UTC', 'UTC', 278, 'CONFIRMED', nil)
      5.times do |i|
        occ = master + ((i + 1) * 7 * 86_400)
        ev.execute('c1', uid, 'Weekly standup', occ.to_i * 1_000_000, (occ.to_i + 1800) * 1_000_000,
                   'UTC', 'UTC', 262, 'CONFIRMED', occ.to_i * 1_000_000)
      end
      # A genuinely single event, for the recurrence filter checks.
      ev.execute('c1', 'solo', 'Standup retro', Time.utc(2026, 3, 1).to_i * 1_000_000,
                 (Time.utc(2026, 3, 1).to_i + 1800) * 1_000_000, 'UTC', 'UTC', 262, 'CONFIRMED', nil)
      ev.close
      db.close
      cal = Calendar.new(calendar_dbs: [path], cache_dir: File.join(dir, 'c'))
      begin
        # Plain search: the series collapses to ONE hit (not six), marked recurring.
        hits = cal.search(query: 'standup', limit: 50).hits
        assert_equal [uid, 'solo'], hits.map { bare(_1) }.sort
        assert hits.find { |h| bare(h) == uid }.recurring, 'folded series is recurring'
        # recurrence:single must NOT leak the occurrence rows — only the real single.
        assert_equal(['solo'], cal.search(query: 'standup', limit: 50, recurring: false).hits.map { bare(_1) })
        # recurrence:recurring surfaces the series exactly once.
        assert_equal([uid], cal.search(query: 'standup', limit: 50, recurring: true).hits.map { bare(_1) })
      ensure
        cal.close
      end
    end
  end

  it 'dates an all-day event by its own day, even west of UTC' do
    # All-day events are stored floating (the date's midnight labelled UTC),
    # while a bare-date bound is local midnight: at UTC-11 that is 11:00 UTC,
    # so comparing the two instants put every all-day event in the day before.
    old_tz = ENV['TZ']
    ENV['TZ'] = 'Pacific/Pago_Pago'
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'cache.sqlite')
      db = SQLite3::Database.new(path)
      db.execute_batch(<<~SQL)
        CREATE TABLE cal_events(cal_id TEXT, id TEXT, title TEXT, event_start INTEGER, event_end INTEGER,
          event_start_tz TEXT, event_end_tz TEXT, flags INTEGER, ical_status TEXT, recurrence_id INTEGER);
        CREATE TABLE cal_properties(item_id TEXT, key TEXT, value BLOB, recurrence_id INTEGER, recurrence_id_tz TEXT, cal_id TEXT);
        CREATE TABLE cal_recurrence(item_id TEXT, cal_id TEXT, icalString TEXT);
      SQL
      us = ->(t) { t.to_i * 1_000_000 }
      ev = db.prepare('INSERT INTO cal_events VALUES (?,?,?,?,?,?,?,?,?,?)')
      ev.execute('c1', 'holiday', 'Company Holiday', us[Time.utc(2026, 6, 1)], us[Time.utc(2026, 6, 2)],
                 'floating', 'floating', 8, 'CONFIRMED', nil)
      # Every Friday since Friday 2 January, all-day (8 | 16 = 24).
      ev.execute('c1', 'rent', 'Rent due', us[Time.utc(2026, 1, 2)], us[Time.utc(2026, 1, 3)],
                 'floating', 'floating', 24, 'CONFIRMED', nil)
      # 10:00 on 1 June in Pago Pago: a timed event keeps the local frame.
      ev.execute('c1', 'call', 'Call', us[Time.utc(2026, 6, 1, 21)], us[Time.utc(2026, 6, 1, 22)],
                 'Pacific/Pago_Pago', 'Pacific/Pago_Pago', 0, 'CONFIRMED', nil)
      ev.close
      db.execute("INSERT INTO cal_recurrence VALUES ('rent','c1','RRULE:FREQ=WEEKLY')")
      db.close
      cal = Calendar.new(calendar_dbs: [path], cache_dir: File.join(dir, 'c'))
      begin
        day = ->(y, m, d) { { after: Time.local(y, m, d), before: Time.local(y, m, d, 23, 59, 59) } }
        ids = ->(range) { cal.search(query: '', limit: 50, **range).hits.map { bare(_1) }.sort }
        assert_equal %w[call holiday], ids[day[2026, 6, 1]]
        assert_equal [], ids[day[2026, 5, 31]]
        assert_equal ['rent'], ids[day[2026, 6, 5]] # a Friday
        assert_equal [], ids[day[2026, 6, 4]]
        # Unranged, the series is dated at its current occurrence: on Friday
        # morning that is today's, not next week's.
        rent = cal.search(query: 'rent', limit: 5, now: Time.local(2026, 6, 5, 8)).hits.first
        assert_equal Time.utc(2026, 6, 5), rent.start
      ensure
        cal.close
      end
    end
  ensure
    ENV['TZ'] = old_tz
  end

  it 'lists each occurrence of a recurring series in a date range, earliest first' do
    # A series is one master row dated at its first occurrence, so before
    # expansion a week's listing never saw a meeting that started in January.
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'cache.sqlite')
      db = SQLite3::Database.new(path)
      db.execute_batch(<<~SQL)
        CREATE TABLE cal_events(cal_id TEXT, id TEXT, title TEXT, event_start INTEGER, event_end INTEGER,
          event_start_tz TEXT, event_end_tz TEXT, flags INTEGER, ical_status TEXT, recurrence_id INTEGER);
        CREATE TABLE cal_properties(item_id TEXT, key TEXT, value BLOB, recurrence_id INTEGER, recurrence_id_tz TEXT, cal_id TEXT);
        CREATE TABLE cal_recurrence(item_id TEXT, cal_id TEXT, icalString TEXT);
      SQL
      us = ->(t) { t.to_i * 1_000_000 }
      ev = db.prepare('INSERT INTO cal_events VALUES (?,?,?,?,?,?,?,?,?,?)')
      # 09:00 Helsinki Mon/Wed/Fri since January; Wednesday the 18th moved to 11:00.
      ev.execute('c1', 'standup', 'Standup', us[Time.utc(2026, 1, 5, 7)], us[Time.utc(2026, 1, 5, 7, 15)],
                 'Europe/Helsinki', 'Europe/Helsinki', 278, 'CONFIRMED', nil)
      ev.execute('c1', 'standup', 'Standup', us[Time.utc(2026, 11, 18, 9)], us[Time.utc(2026, 11, 18, 9, 15)],
                 'Europe/Helsinki', 'Europe/Helsinki', 262, 'CONFIRMED', us[Time.utc(2026, 11, 18, 7)])
      ev.execute('c1', 'solo', 'Planning', us[Time.utc(2026, 11, 19, 10)], us[Time.utc(2026, 11, 19, 11)],
                 'UTC', 'UTC', 262, 'CONFIRMED', nil)
      # Hourly rules don't expand: the stored row stands in when it is in range.
      ev.execute('c1', 'pinger', 'Pinger', us[Time.utc(2026, 11, 17, 12)], us[Time.utc(2026, 11, 17, 13)],
                 'UTC', 'UTC', 278, 'CONFIRMED', nil)
      ev.execute('c1', 'old-pinger', 'Old pinger', us[Time.utc(2025, 1, 1)], us[Time.utc(2025, 1, 1, 1)],
                 'UTC', 'UTC', 278, 'CONFIRMED', nil)
      ev.close
      db.execute("INSERT INTO cal_recurrence VALUES ('standup','c1','RRULE:FREQ=WEEKLY;BYDAY=MO,WE,FR')")
      db.execute("INSERT INTO cal_recurrence VALUES ('pinger','c1','RRULE:FREQ=HOURLY')")
      db.execute("INSERT INTO cal_recurrence VALUES ('old-pinger','c1','RRULE:FREQ=HOURLY')")
      db.close
      cal = Calendar.new(calendar_dbs: [path], cache_dir: File.join(dir, 'c'))
      begin
        week = { after: Time.utc(2026, 11, 15, 22), before: Time.utc(2026, 11, 20, 21, 59, 59) }
        hits = cal.search(query: '', limit: 50, **week).hits
        assert_equal([['standup', Time.utc(2026, 11, 16, 7)], ['pinger', Time.utc(2026, 11, 17, 12)],
                      ['standup', Time.utc(2026, 11, 18, 9)], ['solo', Time.utc(2026, 11, 19, 10)],
                      ['standup', Time.utc(2026, 11, 20, 7)]],
                     hits.map { |h| [bare(h), h.start] })
        assert_equal Time.utc(2026, 11, 16, 7, 15), hits.first.finish
        assert_equal(['solo'], cal.search(query: '', limit: 50, recurring: false, **week).hits.map { bare(_1) })
        # Without a range the series is still one hit.
        assert_equal(['standup'], cal.search(query: 'standup', limit: 50).hits.map { bare(_1) })
      ensure
        cal.close
      end
    end
  end

  it "logs a series it can't expand without a word of what the organizer wrote" do
    hostile = "Call Mira on 555\e[2J"
    previous = ThunderbirdDesktop.logger
    with_calendar do |cal, dir|
      series = { 'zone' => [hostile, nil], 'freq' => ['UTC', "RRULE:FREQ=#{hostile}"],
                 'count' => ['UTC', "RRULE:FREQ=DAILY;COUNT=5000 #{hostile}"],
                 'rule' => ['UTC', "RRULE:FREQ=DAILY;BYDAY=#{hostile}"],
                 'until' => ['UTC', "RRULE:FREQ=DAILY;UNTIL=#{hostile}"],
                 'date' => ['UTC', "EXDATE:#{hostile}"], 'month 13' => ['UTC', 'EXDATE:20261399'],
                 'line' => ['UTC', "#{hostile}:x"] }
      SQLite3::Database.new(File.join(dir, 'cache.sqlite')) do |db|
        series.each do |name, (tz, line)|
          uid = "#{name} #{hostile}"
          db.execute('INSERT INTO cal_events VALUES (?,?,?,?,?,?,?,?,?,?)',
                     ['c1', uid, 'Trap', E4.to_i * 1_000_000, E4.to_i * 1_000_000, tz, tz, 278, 'CONFIRMED', nil])
          db.execute('INSERT INTO cal_recurrence VALUES (?,?,?)', [uid, 'c1', line]) if line
        end
      end
      ThunderbirdDesktop.logger = Logger.new(log = StringIO.new)
      warnings = -> { log.string.scan(/not expanding a recurring event in calendar c1: (.*)/).flatten.sort }
      expected = ['COUNT over 1000', 'FREQ is none of DAILY, WEEKLY, MONTHLY, YEARLY',
                  'a line other than RRULE, EXDATE and RDATE', 'unknown time zone', 'unreadable RRULE',
                  'unreadable date', 'unreadable date', 'unreadable date']
      # With a range every occurrence is worked out, without one the current one: two places that log.
      assert_equal series.size, cal.search(query: 'trap', limit: 50, after: E4 - 1, before: E4 + 1).hits.size
      assert_equal expected, warnings.call
      log.truncate(0)
      cal.search(query: 'trap', limit: 50).hits
      assert_equal expected, warnings.call
      refute_match(/mira|555|\e/i, log.string)
    end
  ensure
    ThunderbirdDesktop.logger = previous
  end

  it 'dates a recurring series at its current occurrence, not its first' do
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'cache.sqlite')
      db = SQLite3::Database.new(path)
      db.execute_batch(<<~SQL)
        CREATE TABLE cal_events(cal_id TEXT, id TEXT, title TEXT, event_start INTEGER, event_end INTEGER,
          event_start_tz TEXT, event_end_tz TEXT, flags INTEGER, ical_status TEXT, recurrence_id INTEGER);
        CREATE TABLE cal_properties(item_id TEXT, key TEXT, value BLOB, recurrence_id INTEGER, recurrence_id_tz TEXT, cal_id TEXT);
        CREATE TABLE cal_recurrence(item_id TEXT, cal_id TEXT, icalString TEXT);
        CREATE TABLE cal_attendees(item_id TEXT, recurrence_id INTEGER, recurrence_id_tz TEXT, cal_id TEXT, icalString TEXT);
      SQL
      us = ->(t) { t.to_i * 1_000_000 }
      ev = db.prepare('INSERT INTO cal_events VALUES (?,?,?,?,?,?,?,?,?,?)')
      # Mondays 09:00 UTC since January; Monday the 23rd moved to Tuesday 10:00.
      ev.execute('c1', 'weekly', 'Weekly review', us[Time.utc(2026, 1, 5, 9)], us[Time.utc(2026, 1, 5, 10)],
                 'UTC', 'UTC', 278, 'CONFIRMED', nil)
      ev.execute('c1', 'weekly', 'Weekly review', us[Time.utc(2026, 11, 24, 10)], us[Time.utc(2026, 11, 24, 11)],
                 'UTC', 'UTC', 262, 'CONFIRMED', us[Time.utc(2026, 11, 23, 9)])
      # Ended in May: its last meeting, not its first.
      ev.execute('c1', 'ended', 'Spring course', us[Time.utc(2026, 1, 5, 9)], us[Time.utc(2026, 1, 5, 10)],
                 'UTC', 'UTC', 278, 'CONFIRMED', nil)
      ev.close
      db.execute("INSERT INTO cal_recurrence VALUES ('weekly','c1','RRULE:FREQ=WEEKLY;BYDAY=MO')")
      db.execute("INSERT INTO cal_recurrence VALUES ('ended','c1','RRULE:FREQ=WEEKLY;BYDAY=MO;UNTIL=20260601T000000Z')")
      db.close
      cal = Calendar.new(calendar_dbs: [path], cache_dir: File.join(dir, 'c'))
      begin
        now = Time.utc(2026, 11, 18, 12) # a Wednesday
        hits = cal.search(query: 'weekly course', limit: 10, now:).hits.to_h { |h| [bare(h), h] }
        assert_equal Time.utc(2026, 11, 24, 10), hits['weekly'].start, 'the moved Monday is the next one'
        assert hits['weekly'].recurring
        assert_equal Time.utc(2026, 5, 25, 9), hits['ended'].start
        assert_equal Time.utc(2026, 5, 25, 10), hits['ended'].finish
        read = cal.read('c1/weekly', now:)
        assert_equal [Time.utc(2026, 11, 24, 10), Time.utc(2026, 11, 24, 11)], [read.start, read.finish]
        assert read.recurring
        assert_equal Time.utc(2026, 11, 30, 9), cal.read('c1/weekly', now: Time.utc(2026, 11, 25, 12)).start
      ensure
        cal.close
      end
    end
  end

  it 'describes an edited occurrence, and the rest of its series, each by its own properties' do
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'cache.sqlite')
      db = SQLite3::Database.new(path)
      db.execute_batch(<<~SQL)
        CREATE TABLE cal_events(cal_id TEXT, id TEXT, title TEXT, event_start INTEGER, event_end INTEGER,
          event_start_tz TEXT, event_end_tz TEXT, flags INTEGER, ical_status TEXT, recurrence_id INTEGER);
        CREATE TABLE cal_properties(item_id TEXT, key TEXT, value BLOB, recurrence_id INTEGER, recurrence_id_tz TEXT, cal_id TEXT);
        CREATE TABLE cal_recurrence(item_id TEXT, cal_id TEXT, icalString TEXT);
        CREATE TABLE cal_attendees(item_id TEXT, recurrence_id INTEGER, recurrence_id_tz TEXT, cal_id TEXT, icalString TEXT);
        INSERT INTO cal_recurrence VALUES ('sync','c1','RRULE:FREQ=WEEKLY');
      SQL
      us = ->(day, hour) { Time.utc(2026, 12, day, hour).to_i * 1_000_000 }
      ev = db.prepare("INSERT INTO cal_events VALUES (?,'sync',?,?,?,'UTC','UTC',?,?,?)")
      prop = db.prepare("INSERT INTO cal_properties VALUES ('sync','LOCATION',?,?,'UTC',?)")
      # Tuesdays 09:00; the 8th is held elsewhere, the 15th lost its location.
      ev.execute('c1', 'Sync', us[1, 9], us[1, 10], 16, 'CONFIRMED', nil)
      prop.execute('Room 1', nil, 'c1')
      ev.execute('c1', 'Sync out', us[8, 11], us[8, 12], 0, 'TENTATIVE', us[8, 9])
      prop.execute('Offsite cafe', us[8, 9], 'c1')
      ev.execute('c1', 'Sync', us[15, 9], us[15, 10], 0, 'CONFIRMED', us[15, 9])
      prop.execute(nil, us[15, 9], 'c1')
      # The same UID in another calendar.
      ev.execute('c2', 'Copy', us[2, 9], us[2, 10], 0, 'CONFIRMED', nil)
      prop.execute('Elsewhere', nil, 'c2')
      [ev, prop].each(&:close)
      db.close
      cal = Calendar.new(calendar_dbs: [path], cache_dir: File.join(dir, 'c'))
      begin
        hits = cal.search(query: '', limit: 9, after: Time.utc(2026, 12, 1), before: Time.utc(2026, 12, 23)).hits
        assert_equal([['Sync', 'Room 1'], %w[Copy Elsewhere], ['Sync out', 'Offsite cafe'], ['Sync', nil],
                      ['Sync', 'Room 1']],
                     hits.map { |h| [h.title, h.location] })
        assert_equal 1, cal.search(query: 'room', limit: 9, now: Time.utc(2026, 12, 3)).hits.size

        read = lambda do |day|
          event = cal.read('c1/sync', now: Time.utc(2026, 12, day, 12))
          [event.title, event.start, event.location, event.status, event.recurring]
        end
        assert_equal ['Sync out', Time.utc(2026, 12, 8, 11), 'Offsite cafe', 'TENTATIVE', true], read[3]
        assert_equal ['Sync', Time.utc(2026, 12, 22, 9), 'Room 1', 'CONFIRMED', true], read[18]
      ensure
        cal.close
      end
    end
  end

  it 'filters by date' do
    with_calendar do |cal|
      ids = cal.search(query: '', limit: 10, after: Time.utc(2026, 5, 20)).hits.map { bare(_1) }
      assert_equal ['e2'], ids # only the June all-day event starts after May 20
    end
  end

  it 'returns same-day events given an inclusive whole-day window' do
    with_calendar do |cal|
      # "tomorrow's meetings" shape: after == before == the day. The
      # backend must see a whole-day window (to its end), so E3 at 10:00 that day is included, not excluded.
      ids = cal.search(query: '', limit: 10,
                       after: Time.utc(2026, 5, 15, 0, 0, 0),
                       before: Time.utc(2026, 5, 15, 23, 59, 59)).hits.map { bare(_1) }
      assert_equal ['e3'], ids
    end
  end

  it 'reads full event detail' do
    with_calendar do |cal|
      rec = cal.read('c1/e1')
      assert_equal 'Team standup', rec.title
      assert_equal 'Zoom room A', rec.location
      assert_equal 'daily engineering standup', rec.description
      assert_equal 'CONFIRMED', rec.status
      assert_nil cal.read('c1/nope')
      assert_nil cal.read('c2/e1')
      assert_nil cal.read('e1')
    end
  end

  it 'reads attendees as typed IcalLine::Attendee values' do
    with_calendar do |cal|
      people = cal.read('c1/e1').attendees
      # organizer sorts first.
      org = people.first
      assert org.organizer?
      assert_equal 'Ann Boss', org.name
      assert_equal 'ann@example.com', org.email
      # quoted CN keeps its interior comma; the mailto: value gives the email.
      martin = people.find { |p| p.email == 'martin@example.com' }
      assert_equal 'Vysny, Martin', martin.name
      assert_equal 'ACCEPTED', martin.status
      refute martin.organizer?
      # no CN/EMAIL param ⇒ name falls back to the mailto: address.
      bob = people.find { |p| p.email == 'bob@example.com' }
      assert_equal 'bob@example.com', bob.name
      assert bob.optional?
    end
  end

  # Yields a calendar of these rows, +[id, title, start, flags, recurrence_id]+,
  # and recurrence lines by id.
  def with_rows(rows, lines = {})
    Dir.mktmpdir do |dir|
      path = make_calendar(dir)
      db = SQLite3::Database.new(path)
      db.execute('DELETE FROM cal_events')
      rows.each do |id, title, start, flags, original|
        db.execute('INSERT INTO cal_events VALUES (?,?,?,?,?,?,?,?,?,?)',
                   ['c1', id, title, start.to_i * 1_000_000, (start.to_i + 3600) * 1_000_000, 'UTC', 'UTC', flags,
                    'CONFIRMED', original && (original.to_i * 1_000_000)])
      end
      lines.each { |id, line| db.execute('INSERT INTO cal_recurrence VALUES (?,?,?)', [id, 'c1', line]) }
      db.close
      cal = Calendar.new(calendar_dbs: [path], cache_dir: File.join(dir, 'cache'))
      yield cal, path
      cal.close
    end
  end

  it 'shows a series whose every occurrence was moved at a date it takes place' do
    old = Time.utc(2027, 1, 5, 10)
    now = Time.utc(2027, 1, 3)
    # A lone invitation to one occurrence comes with a master without a title.
    [['Plan', now], [nil, now], ['Plan', Time.utc(2027, 3, 1)]].each do |title, today|
      with_rows([['m', title, old, 16, nil], ['m', 'Plan moved', old + 86_400, 0, old]],
                'm' => 'RRULE:FREQ=WEEKLY;COUNT=1') do |cal|
        event = cal.read('c1/m', now: today)
        assert_equal ['Plan moved', old + 86_400, true], [event.title, event.start, event.recurring]
        assert_equal([['Plan moved', old + 86_400]],
                     cal.search(query: 'plan', limit: 5, now: today).hits.map { [_1.title, _1.start] })
      end
    end
  end

  it 'still finds a series of which nothing is left' do
    old = Time.utc(2027, 1, 5, 10)
    with_rows([['m', 'Plan', old, 16, nil]], 'm' => "RRULE:FREQ=WEEKLY;COUNT=1\r\nEXDATE:20270105T100000Z") do |cal|
      assert_equal 'Plan', cal.read('c1/m').title
      assert_equal 1, cal.search(query: 'plan', limit: 5).hits.size
    end
  end

  it 'takes 1970-01-01 for the date it is' do
    with_rows([['b', 'Birthday', Time.at(0), 24, nil]], 'b' => 'RRULE:FREQ=YEARLY') do |cal|
      found = cal.search(query: 'birthday', limit: 5, after: Time.utc(2026, 12, 30), before: Time.utc(2027, 2, 1)).hits
      assert_equal [Time.utc(2027, 1, 1)], found.map(&:start)
    end
  end

  it 'keeps an event that is in two calendars apart' do
    ten = Time.utc(2027, 1, 5, 10)
    with_rows([['u/1', 'Old plan', ten, 0, nil]]) do |cal, path|
      db = SQLite3::Database.new(path)
      db.execute("INSERT INTO cal_events SELECT 'c2', id, 'New plan', event_start + 14400000000, event_end, 'UTC', " \
                 "'UTC', 16, 'CONFIRMED', NULL FROM cal_events")
      db.execute("INSERT INTO cal_recurrence VALUES ('u/1','c2','RRULE:FREQ=WEEKLY')")
      db.close
      [{ after: ten, before: ten + 86_400 }, { now: ten }].each do |range|
        hits = cal.search(query: 'plan', limit: 5, **range).hits.sort_by(&:id)
        assert_equal %w[c1/u/1 c2/u/1], hits.map(&:id)
        assert_equal([['Old plan', ten, false], ['New plan', ten + 14_400, true]],
                     hits.map { cal.read(_1.id, now: ten) }.map { [_1.title, _1.start, _1.recurring] })
      end
    end
  end

  it 'lists a series to the end of a long range, the earliest first' do
    first = Time.utc(2018, 1, 1, 9)
    with_rows([['w', 'Weekly', first, 16, nil], ['one', 'Once', Time.utc(2025, 6, 2), 0, nil]],
              'w' => 'RRULE:FREQ=WEEKLY') do |cal|
      range = { after: Time.utc(2020, 1, 1), before: Time.utc(2026, 1, 10) }
      all = cal.search(query: '', limit: 1000, **range).hits
      assert_equal [315, Time.utc(2020, 1, 6, 9), Time.utc(2026, 1, 5, 9)], [all.size, all.first.start, all.last.start]
      assert_equal all.first(3), cal.search(query: '', limit: 3, **range).hits
      assert_equal all.last(200), cal.search(query: '', limit: 1000, **range, after: all[-200].start).hits
    end
  end
end
