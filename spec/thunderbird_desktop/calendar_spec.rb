# frozen_string_literal: true

require 'tmpdir'
require 'sqlite3'

describe ThunderbirdDesktop::Calendar do
  Calendar = ThunderbirdDesktop::Calendar

  E1 = Time.utc(2026, 5, 1, 7, 0, 0)      # timed, Helsinki
  E2 = Time.utc(2026, 6, 1, 0, 0, 0)      # all-day
  E3 = Time.utc(2026, 5, 15, 10, 0, 0)    # timed, UTC
  E4 = Time.utc(2026, 5, 8, 9, 0, 0)      # timed, recurring

  # @return [String] the id that search and read use, of an event with this UID.
  def id_of(uid) = "#{ThunderbirdDesktop::Testing::FakeProfile::CALENDAR}/#{uid}"

  # @return [String] the UID in a hit's id.
  def bare(hit) = hit.id.sub(%r{\Afake-calendar(@\d+)?/}, '')

  # Yields a FakeProfile to put events in, and the calendar over it.
  def with_fake
    Dir.mktmpdir do |dir|
      fake = ThunderbirdDesktop::Testing::FakeProfile.new(File.join(dir, 'profile'))
      cal = Calendar.new(profile: fake.profile, cache_dir: File.join(dir, 'cache'))
      yield fake, cal
    ensure
      cal&.close
    end
  end

  # @return [Array<Array(String, Symbol)>] each calendar's name and reason.
  def pairs(unsearched) = unsearched.map { [_1.name, _1.reason] }

  # Adds a row that FakeProfile#event can't write:
  #
  #   insert(fake, 'cal_recurrence', item_id: 'e1', icalString: 'EXDATE:20270105T100000Z')
  def insert(fake, table, cal_id: ThunderbirdDesktop::Testing::FakeProfile::CALENDAR, **values)
    values = { cal_id:, **values }.transform_values { |v| v.is_a?(Time) ? v.to_i * 1_000_000 : v }
    SQLite3::Database.new(fake.profile.calendar_local_db) do |db|
      db.execute("INSERT INTO #{table}(#{values.keys.join(',')}) VALUES (#{(['?'] * values.size).join(',')})",
                 values.values)
    end
  end

  # Adds an event's row alone. With +recurrence_id+ it is the edited occurrence
  # of a series that would have started then; as in Thunderbird, it lacks the
  # series' recurrence flag.
  def insert_event(fake, uid, title, start, finish = start + 3600, tz: 'UTC', flags: 262, ical_status: 'CONFIRMED',
                   **more)
    insert(fake, 'cal_events', id: uid, title:, event_start: start, event_end: finish, event_start_tz: tz,
                               event_end_tz: tz, flags:, ical_status:, **more)
  end

  # Has Thunderbird's settings name another calendar; a later value for one wins.
  def register(fake, id, **prefs)
    prefs = { name: id, type: 'storage', uri: 'moz-storage-calendar://', **prefs }
    lines = prefs.map { |name, value| "user_pref(\"calendar.registry.#{id}.#{name}\", #{value.inspect});\n" }
    File.write(fake.profile.prefs_path, lines.join, mode: 'a')
  end

  def with_calendar
    with_fake do |fake, cal|
      fake.event(id: 'e1', title: 'Team standup', start: E1, finish: E1 + 1800, tz: 'Europe/Helsinki',
                 location: 'Zoom room A', description: 'daily engineering standup',
                 attendees: ['"Vysny, Martin" <martin@example.com>'])
      # An organizer with an EMAIL param, and a guest whose address is only in the mailto: value.
      ['ORGANIZER;CN=Ann Boss;EMAIL=ann@example.com:mailto:ann@example.com',
       'ATTENDEE;PARTSTAT=TENTATIVE;ROLE=OPT-PARTICIPANT;CUTYPE=INDIVIDUAL:mailto:bob@example.com']
        .each { |line| insert(fake, 'cal_attendees', item_id: 'e1', icalString: line) }
      fake.event(id: 'e2', title: 'Company Holiday', start: E2, all_day: true)
      fake.event(id: 'e3', title: 'Lunch with Bob', start: E3)
      # One occurrence, so that its date doesn't depend on today's.
      fake.event(id: 'e4', title: 'Weekly sync', start: E4, finish: E4 + 1800, repeats: 'FREQ=WEEKLY;COUNT=1')
      yield cal, fake
    end
  end

  # One user's close must not strand a co-owner, so #close
  # only drops the connections and the next query reopens them.
  it 'reopens after a co-owner closes, rather than failing' do
    with_calendar do |cal|
      assert_equal 4, cal.event_count
      cal.close
      assert_equal 4, cal.event_count
      assert_equal 'Team standup', cal.read(id_of('e1')).title
    end
  end

  it 'counts cached events' do
    with_calendar { |cal| assert_equal 4, cal.event_count }
    with_fake { |_, cal| assert_equal 0, cal.event_count }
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
    with_fake do |fake, cal|
      fake.event(id: 'a1', title: 'Hammer Dröp on a boat', start: E3, location: 'Café Zürich')
      # the reported bug: accented title found by an un-accented query.
      assert_equal(['a1'], cal.search(query: 'drop', limit: 10).hits.map { bare(_1) })
      # and the reverse: un-accented query text against an accented location.
      assert_equal(['a1'], cal.search(query: 'zurich', limit: 10).hits.map { bare(_1) })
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
    with_fake do |fake, cal|
      # Fallback (OR) ranking: neither title has "kickoff meeting" *adjacent*,
      # so the phrase gate finds nothing and both events fall back to OR recall.
      # 'both' is the OLDER event but matches two words; 'one' is NEWER but
      # matches a single word. Score must win over recency ⇒ 'both' first.
      fake.event(id: 'both', title: 'Kickoff for the big meeting', start: E1)
      fake.event(id: 'one', title: 'Weekly meeting', start: E3)
      # 'kickoff' hits only 'both'; 'meeting' hits both events.
      assert_equal(%w[both one], cal.search(query: 'kickoff meeting', limit: 10).hits.map { bare(_1) })
    end
  end

  it 'prefers an adjacent-phrase match and suppresses single-common-word noise' do
    with_fake do |fake, cal|
      # The reported bug: query "hang around" flooded with events whose only
      # link is the common word "around" in a description. 'phrase' has the
      # words adjacent (in the title); 'noise' matches only "around" (in its
      # description). Once a phrase hit exists, the noise must be dropped.
      fake.event(id: 'phrase', title: 'Hammer Dröp hang around', start: E1)
      fake.event(id: 'noise', title: 'Quarterly Product Release', start: E3,
                 description: 'This time around we review the results')
      # phrase-first: only the adjacent match survives.
      assert_equal(['phrase'], cal.search(query: 'hang around', limit: 10).hits.map { bare(_1) })
      # a scattered query (no adjacency anywhere) falls back to OR recall,
      # returning both — 'noise' (both words) ranked above 'phrase' (one word).
      assert_equal(%w[noise phrase], cal.search(query: 'around review', limit: 10).hits.map { bare(_1) })
    end
  end

  it 'folds a recurring series split across UID_R<datetime> masters into one hit' do
    with_fake do |fake, cal|
      # Google stores a "this-and-following" edit as a new master whose UID
      # carries an _R<ical-datetime> suffix. All are one logical series and
      # must fold to a single hit — not one per split (the 22-dupe bug).
      fake.event(id: 'abc123@google.com', title: 'Weekly hangout', start: E1, repeats: 'FREQ=WEEKLY')
      fake.event(id: 'abc123_R20200227T113000@google.com', title: 'Weekly hangout', start: E3, repeats: 'FREQ=WEEKLY')
      hits = cal.search(query: 'hangout', limit: 10).hits
      assert_equal 1, hits.size, 'the base + _R split fold into one series'
      assert hits.first.recurring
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
    with_fake do |fake, cal|
      id = fake.event(title: 'Standup', start: Time.utc(2026, 1, 5, 9), repeats: 'FREQ=DAILY;COUNT=5')
      pages = [3, 5].map { |limit| cal.search(after: Time.utc(2026), limit:) }
      assert_equal([[[id] * 3, true], [[id] * 5, false]], pages.map { [_1.hits.map { |h| id_of(bare(h)) }, _1.more?] })
    end
  end

  it 'decodes the all-day and recurrence flags and UTC instants' do
    with_calendar do |cal, fake|
      # As Thunderbird writes them: FakeProfile takes its flags from the code under test.
      SQLite3::Database.new(fake.profile.calendar_local_db) do |db|
        { 'e1' => 262, 'e2' => 8, 'e4' => 278 }
          .each { |uid, flags| db.execute('UPDATE cal_events SET flags = ? WHERE id = ?', [flags, uid]) }
      end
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
    with_fake do |fake, cal|
      uid = 'series@google.com'
      master = Time.utc(2026, 2, 6, 11, 30, 0)
      fake.event(id: uid, title: 'Weekly standup', start: master, repeats: 'FREQ=WEEKLY')
      (1..5).map { |week| master + (week * 7 * 86_400) }
            .each { |start| insert_event(fake, uid, 'Weekly standup', start, recurrence_id: start) }
      # A genuinely single event, for the recurrence filter checks.
      fake.event(id: 'solo', title: 'Standup retro', start: Time.utc(2026, 3, 1))
      # Plain search: the series collapses to ONE hit (not six), marked recurring.
      hits = cal.search(query: 'standup', limit: 50).hits
      assert_equal [uid, 'solo'], hits.map { bare(_1) }.sort
      assert hits.find { |h| bare(h) == uid }.recurring, 'folded series is recurring'
      # recurrence:single must NOT leak the occurrence rows — only the real single.
      assert_equal(['solo'], cal.search(query: 'standup', limit: 50, recurring: false).hits.map { bare(_1) })
      # recurrence:recurring surfaces the series exactly once.
      assert_equal([uid], cal.search(query: 'standup', limit: 50, recurring: true).hits.map { bare(_1) })
    end
  end

  it 'dates an all-day event by its own day, even west of UTC' do
    # All-day events are stored floating (the date's midnight labelled UTC),
    # while a bare-date bound is local midnight: at UTC-11 that is 11:00 UTC,
    # so comparing the two instants put every all-day event in the day before.
    old_tz = ENV['TZ']
    ENV['TZ'] = 'Pacific/Pago_Pago'
    with_fake do |fake, cal|
      fake.event(id: 'holiday', title: 'Company Holiday', start: Time.utc(2026, 6, 1), all_day: true)
      # Every Friday since Friday 2 January.
      fake.event(id: 'rent', title: 'Rent due', start: Time.utc(2026, 1, 2), all_day: true, repeats: 'FREQ=WEEKLY')
      # 10:00 on 1 June in Pago Pago: a timed event keeps the local frame.
      fake.event(id: 'call', title: 'Call', start: Time.utc(2026, 6, 1, 21), tz: 'Pacific/Pago_Pago')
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
    end
  ensure
    ENV['TZ'] = old_tz
  end

  it 'lists each occurrence of a recurring series in a date range, earliest first' do
    # A series is one master row dated at its first occurrence, so before
    # expansion a week's listing never saw a meeting that started in January.
    with_fake do |fake, cal|
      # 09:00 Helsinki Mon/Wed/Fri since January; Wednesday the 18th moved to 11:00.
      fake.event(id: 'standup', title: 'Standup', start: Time.utc(2026, 1, 5, 7), finish: Time.utc(2026, 1, 5, 7, 15),
                 tz: 'Europe/Helsinki', repeats: 'FREQ=WEEKLY;BYDAY=MO,WE,FR')
      insert_event(fake, 'standup', 'Standup', Time.utc(2026, 11, 18, 9), Time.utc(2026, 11, 18, 9, 15),
                   tz: 'Europe/Helsinki', recurrence_id: Time.utc(2026, 11, 18, 7))
      fake.event(id: 'solo', title: 'Planning', start: Time.utc(2026, 11, 19, 10))
      # Hourly rules don't expand: the stored row stands in when it is in range.
      fake.event(id: 'pinger', title: 'Pinger', start: Time.utc(2026, 11, 17, 12), repeats: 'FREQ=HOURLY')
      fake.event(id: 'old-pinger', title: 'Old pinger', start: Time.utc(2025, 1, 1), repeats: 'FREQ=HOURLY')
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
    end
  end

  it "logs a series it can't expand without a word of what the organizer wrote" do
    hostile = "Call Mira on 555\e[2J"
    previous = ThunderbirdDesktop.logger
    with_fake do |fake, cal|
      series = { 'zone' => [hostile, nil], 'freq' => ['UTC', "RRULE:FREQ=#{hostile}"],
                 'count' => ['UTC', "RRULE:FREQ=DAILY;COUNT=5000 #{hostile}"],
                 'rule' => ['UTC', "RRULE:FREQ=DAILY;BYDAY=#{hostile}"],
                 'until' => ['UTC', "RRULE:FREQ=DAILY;UNTIL=#{hostile}"],
                 'date' => ['UTC', "EXDATE:#{hostile}"], 'month 13' => ['UTC', 'EXDATE:20261399'],
                 'line' => ['UTC', "#{hostile}:x"] }
      series.each do |name, (tz, line)|
        uid = "#{name} #{hostile}"
        insert_event(fake, uid, 'Trap', E4, tz:, flags: 278)
        insert(fake, 'cal_recurrence', item_id: uid, icalString: line) if line
      end
      ThunderbirdDesktop.logger = Logger.new(log = StringIO.new)
      warnings = -> { log.string.scan(/not expanding a recurring event in calendar fake-calendar: (.*)/).flatten.sort }
      expected = ['COUNT over 1000', 'FREQ is none of DAILY, WEEKLY, MONTHLY, YEARLY',
                  'a line other than RRULE, EXDATE and RDATE', 'unknown time zone', 'unreadable RRULE',
                  'unreadable date', 'unreadable date', 'unreadable date']
      # With a range every occurrence is worked out, without one the current one: two places that log.
      assert_equal series.size, cal.search(query: 'trap', limit: 50, after: E4 - 1, before: E4 + 1).hits.size
      assert_equal expected, warnings.call
      log.truncate(0)
      cal.search(query: 'trap', limit: 50).hits
      assert_equal expected, warnings.call
      # Not a bare 555, which a line's own time may hold.
      refute_match(/mira|on 555|\e/i, log.string)
    end
  ensure
    ThunderbirdDesktop.logger = previous
  end

  it 'dates a recurring series at its current occurrence, not its first' do
    with_fake do |fake, cal|
      # Mondays 09:00 UTC since January; Monday the 23rd moved to Tuesday 10:00.
      fake.event(id: 'weekly', title: 'Weekly review', start: Time.utc(2026, 1, 5, 9), repeats: 'FREQ=WEEKLY;BYDAY=MO')
      insert_event(fake, 'weekly', 'Weekly review', Time.utc(2026, 11, 24, 10),
                   recurrence_id: Time.utc(2026, 11, 23, 9))
      # Ended in May: its last meeting, not its first.
      fake.event(id: 'ended', title: 'Spring course', start: Time.utc(2026, 1, 5, 9),
                 repeats: 'FREQ=WEEKLY;BYDAY=MO;UNTIL=20260601T000000Z')
      now = Time.utc(2026, 11, 18, 12) # a Wednesday
      hits = cal.search(query: 'weekly course', limit: 10, now:).hits.to_h { |h| [bare(h), h] }
      assert_equal Time.utc(2026, 11, 24, 10), hits['weekly'].start, 'the moved Monday is the next one'
      assert hits['weekly'].recurring
      assert_equal Time.utc(2026, 5, 25, 9), hits['ended'].start
      assert_equal Time.utc(2026, 5, 25, 10), hits['ended'].finish
      read = cal.read(id_of('weekly'), now:)
      assert_equal [Time.utc(2026, 11, 24, 10), Time.utc(2026, 11, 24, 11)], [read.start, read.finish]
      assert read.recurring
      assert_equal Time.utc(2026, 11, 30, 9), cal.read(id_of('weekly'), now: Time.utc(2026, 11, 25, 12)).start
    end
  end

  it 'describes an edited occurrence, and the rest of its series, each by its own properties' do
    with_fake do |fake, cal|
      at = ->(day, hour) { Time.utc(2026, 12, day, hour) }
      located = lambda do |value, **row|
        insert(fake, 'cal_properties', item_id: 'sync', key: 'LOCATION', value:, **row)
      end
      # Tuesdays 09:00; the 8th is held elsewhere, the 15th lost its location.
      fake.event(id: 'sync', title: 'Sync', start: at[1, 9], location: 'Room 1', repeats: 'FREQ=WEEKLY')
      insert_event(fake, 'sync', 'Sync out', at[8, 11], ical_status: 'TENTATIVE', recurrence_id: at[8, 9])
      located['Offsite cafe', recurrence_id: at[8, 9]]
      insert_event(fake, 'sync', 'Sync', at[15, 9], recurrence_id: at[15, 9])
      located[nil, recurrence_id: at[15, 9]]
      # The same UID in another calendar.
      register(fake, 'other')
      insert_event(fake, 'sync', 'Copy', at[2, 9], cal_id: 'other')
      located['Elsewhere', cal_id: 'other']
      hits = cal.search(query: '', limit: 9, after: Time.utc(2026, 12, 1), before: Time.utc(2026, 12, 23)).hits
      assert_equal([['Sync', 'Room 1'], %w[Copy Elsewhere], ['Sync out', 'Offsite cafe'], ['Sync', nil],
                    ['Sync', 'Room 1']],
                   hits.map { |h| [h.title, h.location] })
      assert_equal 1, cal.search(query: 'room', limit: 9, now: Time.utc(2026, 12, 3)).hits.size

      read = lambda do |day|
        event = cal.read(id_of('sync'), now: Time.utc(2026, 12, day, 12))
        [event.title, event.start, event.location, event.status, event.recurring]
      end
      assert_equal ['Sync out', Time.utc(2026, 12, 8, 11), 'Offsite cafe', 'TENTATIVE', true], read[3]
      assert_equal ['Sync', Time.utc(2026, 12, 22, 9), 'Room 1', 'CONFIRMED', true], read[18]
    end
  end

  it 'filters by date' do
    with_calendar do |cal|
      ids = cal.search(query: '', limit: 10, after: Time.utc(2026, 5, 20)).hits.map { bare(_1) }
      assert_equal ['e2'], ids # only the June all-day event starts after May 20
    end
  end

  it 'finds what is already under way when the range begins, but not what ends as it does' do
    monday = Time.utc(2027, 1, 18)
    hour = 3600
    with_fake do |fake, cal|
      fake.event(id: 'train', title: 'Night train', start: monday - (2 * hour), finish: monday + (7 * hour))
      fake.event(id: 'party', title: 'Party', start: monday - (3 * hour), finish: monday)
      insert_event(fake, 'instant', 'Reminder', monday, monday)
      insert_event(fake, 'endless', 'No end', monday, nil)
      # Nights 22:00 to 06:00, of which Sunday's was moved into Monday.
      fake.event(id: 'shift', title: 'Shift', start: monday - (74 * hour), finish: monday - (66 * hour),
                 repeats: 'FREQ=DAILY')
      insert_event(fake, 'shift', 'Shift', monday - hour, monday + hour, recurrence_id: monday - (2 * hour))
      # It isn't expanded, so its one stored row counts.
      fake.event(id: 'pinger', title: 'Pinger', start: monday - hour, finish: monday + hour, repeats: 'FREQ=HOURLY')
      found = ->(range) { cal.search(limit: 20, **range).hits.map { |h| [bare(h), (h.start - monday) / hour] }.sort }
      day = [['endless', 0.0], ['instant', 0.0], ['pinger', -1.0], ['shift', -1.0], ['shift', 22.0], ['train', -2.0]]
      assert_equal day, found[{ after: monday, before: monday + (24 * hour) - 1 }]
      assert_equal [['shift', 22.0]], found[{ after: monday + (28 * hour), before: monday + (29 * hour) }]
      assert_empty found[{ after: monday + (30 * hour), before: monday + (31 * hour) }]
    end
  end

  it 'finds a whole-day event on each of its days and no other, even west of UTC' do
    old_tz = ENV['TZ']
    ENV['TZ'] = 'Pacific/Pago_Pago'
    with_fake do |fake, cal|
      fake.event(id: 'vacation', title: 'Vacation', start: Time.local(2027, 1, 18), finish: Time.local(2027, 1, 20),
                 all_day: true)
      # Weekends, from Saturday 2 January.
      fake.event(id: 'cabin', title: 'Cabin', start: Time.local(2027, 1, 2), finish: Time.local(2027, 1, 3),
                 all_day: true, repeats: 'FREQ=WEEKLY')
      days = lambda do |title|
        (15..25).select do |day|
          cal.search(query: title, limit: 5, after: Time.local(2027, 1, day),
                     before: Time.local(2027, 1, day, 23, 59, 59)).hits.any?
        end
      end
      assert_equal [18, 19, 20], days['vacation']
      assert_equal [16, 17, 23, 24], days['cabin']
    end
  ensure
    ENV['TZ'] = old_tz
  end

  it 'takes a whole-day event without an end, or that ends as it starts, for one day' do
    day = Time.utc(2027, 1, 18)
    with_fake do |fake, cal|
      insert_event(fake, 'null', 'Birthday', day, nil, tz: 'floating', flags: 8)
      insert_event(fake, 'same', 'Birthday', day, day, tz: 'floating', flags: 8)
      # A series of them, a week earlier; and a timed one without a length, which stays an instant.
      insert_event(fake, 'weekly', 'Birthday', day - (7 * 86_400), day - (7 * 86_400), tz: 'floating', flags: 24)
      insert(fake, 'cal_recurrence', item_id: 'weekly', icalString: 'RRULE:FREQ=WEEKLY')
      insert_event(fake, 'instant', 'Reminder', Time.local(2027, 1, 18), Time.local(2027, 1, 18))
      found = lambda do |mday|
        cal.search(limit: 9, after: Time.local(2027, 1, mday, 12), before: Time.local(2027, 1, mday, 13)).hits
      end
      assert_equal(%w[null same weekly], found[18].map { bare(_1) }.sort)
      assert_equal([day + 86_400], found[18].map(&:finish).uniq)
      assert_equal([day + 86_400], found[18].map { cal.read(_1.id).finish }.uniq)
      assert_empty found[17]
      assert_empty found[19]
    end
  end

  it 'ends an overnight occurrence by the clock on the wall, also when the clocks change that night' do
    with_fake do |fake, cal|
      # 22:00 to 06:00 in Helsinki, which is 04:00 UTC in winter and 03:00 in summer.
      fake.event(id: 'shift', title: 'Shift', start: Time.utc(2027, 1, 4, 20), finish: Time.utc(2027, 1, 5, 4),
                 tz: 'Europe/Helsinki', repeats: 'FREQ=DAILY')
      found = lambda do |*from|
        after = Time.utc(*from)
        cal.search(limit: 9, after:, before: after + 900).hits.map { |h| [h.start, h.finish, cal.read(h.id).finish] }
      end
      # The night of nine hours.
      long = Time.utc(2027, 10, 31, 4)
      assert_equal [[Time.utc(2027, 10, 30, 19), long, long]], found[2027, 10, 31, 3, 15]
      assert_empty found[2027, 10, 31, 4]
      # The night of seven.
      short = Time.utc(2027, 3, 28, 3)
      assert_equal [[Time.utc(2027, 3, 27, 20), short, short]], found[2027, 3, 28, 2, 30]
      assert_empty found[2027, 3, 28, 3, 0]
      assert_empty found[2027, 3, 28, 3, 30]
    end
  end

  it 'lists a long series for two years from an after, whatever its length' do
    with_fake do |fake, cal|
      start = Time.utc(2020, 1, 1)
      fake.event(id: 'era', title: 'Era', start:, finish: Time.utc(2025, 1, 1), repeats: 'FREQ=YEARLY')
      assert_equal((2022..2028).to_a, cal.search(after: Time.utc(2026, 6, 1), limit: 50).hits.map { _1.start.year })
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
      rec = cal.read(id_of('e1'))
      assert_equal 'Team standup', rec.title
      assert_equal 'Zoom room A', rec.location
      assert_equal 'daily engineering standup', rec.description
      assert_equal 'CONFIRMED', rec.status
      assert_nil cal.read(id_of('nope'))
      assert_nil cal.read('other/e1')
      assert_nil cal.read('e1')
    end
  end

  it 'reads attendees as typed IcalLine::Attendee values' do
    with_calendar do |cal|
      people = cal.read(id_of('e1')).attendees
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

  it 'shows a series whose every occurrence was moved at a date it takes place' do
    old = Time.utc(2027, 1, 5, 10)
    now = Time.utc(2027, 1, 3)
    # A lone invitation to one occurrence comes with a master without a title.
    [['Plan', now], [nil, now], ['Plan', Time.utc(2027, 3, 1)]].each do |title, today|
      with_fake do |fake, cal|
        fake.event(id: 'm', title:, start: old, repeats: 'FREQ=WEEKLY;COUNT=1')
        insert_event(fake, 'm', 'Plan moved', old + 86_400, recurrence_id: old)
        event = cal.read(id_of('m'), now: today)
        assert_equal ['Plan moved', old + 86_400, true], [event.title, event.start, event.recurring]
        assert_equal([['Plan moved', old + 86_400]],
                     cal.search(query: 'plan', limit: 5, now: today).hits.map { [_1.title, _1.start] })
      end
    end
  end

  it 'still finds a series of which nothing is left' do
    old = Time.utc(2027, 1, 5, 10)
    with_fake do |fake, cal|
      fake.event(id: 'm', title: 'Plan', start: old, repeats: 'FREQ=WEEKLY;COUNT=1')
      insert(fake, 'cal_recurrence', item_id: 'm', icalString: 'EXDATE:20270105T100000Z')
      assert_equal 'Plan', cal.read(id_of('m')).title
      assert_equal 1, cal.search(query: 'plan', limit: 5).hits.size
    end
  end

  it 'takes 1970-01-01 for the date it is' do
    with_fake do |fake, cal|
      fake.event(id: 'b', title: 'Birthday', start: Time.at(0).utc, all_day: true, repeats: 'FREQ=YEARLY')
      found = cal.search(query: 'birthday', limit: 5, after: Time.utc(2026, 12, 30), before: Time.utc(2027, 2, 1)).hits
      assert_equal [Time.utc(2027, 1, 1)], found.map(&:start)
    end
  end

  it 'keeps an event that is in two calendars apart' do
    ten = Time.utc(2027, 1, 5, 10)
    with_fake do |fake, cal|
      fake.event(id: 'u/1', title: 'Old plan', start: ten)
      register(fake, 'other')
      insert_event(fake, 'u/1', 'New plan', ten + 14_400, flags: 16, cal_id: 'other')
      insert(fake, 'cal_recurrence', item_id: 'u/1', icalString: 'RRULE:FREQ=WEEKLY', cal_id: 'other')
      [{ after: ten, before: ten + 86_400 }, { now: ten }].each do |range|
        hits = cal.search(query: 'plan', limit: 5, **range).hits.sort_by(&:id)
        assert_equal [id_of('u/1'), "other@#{(ten + 14_400).to_i}/u/1"], hits.map(&:id)
        assert_equal([['Old plan', ten, false], ['New plan', ten + 14_400, true]],
                     hits.map { cal.read(_1.id, now: ten) }.map { [_1.title, _1.start, _1.recurring] })
      end
    end
  end

  it 'reads the occurrence that was found, wherever the series is now' do
    first = Time.utc(2027, 1, 6, 10) # a Wednesday
    week = 7 * 86_400
    now = first + 3600
    with_fake do |fake, cal|
      fake.event(id: 'sync', title: 'Sync', start: first, location: 'Room 1', repeats: 'FREQ=WEEKLY')
      insert_event(fake, 'sync', 'Sync', first + week + 3600, recurrence_id: first + week)
      insert(fake, 'cal_properties', item_id: 'sync', key: 'LOCATION', value: 'Room 2', recurrence_id: first + week)
      hits = cal.search(query: 'sync', after: first, before: first + (3 * week), limit: 9).hits
      assert_equal 4, hits.map(&:id).uniq.size
      hits += cal.search(query: 'sync', limit: 1, now:).hits
      hits.each do |hit|
        event = cal.read(hit.id, now:)
        assert_equal(hit.to_h, event.to_h.slice(*hit.to_h.keys))
      end
      assert_equal ['Room 2', first + week + 3600], [hits[1].location, hits[1].start]

      # Moved after it was found, it is still the same occurrence; deleted, it is gone.
      third, fourth = hits[2, 2].map(&:id)
      insert_event(fake, 'sync', 'Sync moved', first + (2 * week) + 7200, recurrence_id: first + (2 * week))
      insert(fake, 'cal_recurrence', item_id: 'sync', icalString: 'EXDATE:20270127T100000Z')
      assert_equal ['Sync moved', first + (2 * week) + 7200, third],
                   [cal.read(third, now:).title, cal.read(third, now:).start, cal.read(third, now:).id]
      assert_nil cal.read(fourth, now:)
      assert_nil cal.read(fourth.sub(/@\d+/, '@1'), now:)
    end
  end

  it "reads the one stored occurrence of a series it can't expand" do
    start = Time.utc(2027, 1, 6, 10)
    range = { after: start - 86_400, before: start + 86_400 }
    with_fake do |fake, cal|
      fake.event(id: 'ping', title: 'Ping', start:, repeats: 'FREQ=HOURLY')
      # Later than the stored one, so the current one for a program that asks between them.
      insert_event(fake, 'ping', 'Ping moved', start + 7200, recurrence_id: start + 3600)
      hits = cal.search(limit: 5, **range).hits
      assert_equal(['Ping', 'Ping moved'], hits.map { cal.read(_1.id, now: start + 86_400).title })
      assert_nil cal.read(hits.first.id.sub(/@\d+/, "@#{start.to_i + 60}"))
      # Edited, the stored one is no longer an occurrence of its own.
      insert_event(fake, 'ping', 'First moved', start + 60, recurrence_id: start)
      assert_equal(['First moved', 'Ping moved'], cal.search(limit: 5, **range).hits.map(&:title))
    end
  end

  it "takes an event's UID for no more than that" do
    with_fake do |fake, cal|
      start = Time.utc(2027, 1, 6, 10)
      ["a@#{start.to_i}/b", "@#{start.to_i}/b", "b@#{start.to_i}", "line\nbreak/"].each do |uid|
        id = fake.event(title: "UID #{uid}", start:, id: uid)
        assert_equal ["UID #{uid}", id], [cal.read(id).title, cal.read(id).id]
      end
      assert_nil cal.read('')
    end
  end

  it "names each hit's calendar, and the calendars that weren't searched" do
    ten = Time.utc(2027, 1, 5, 10)
    with_fake do |fake, cal|
      # As Thunderbird writes them.
      File.write(fake.profile.prefs_path, <<~JS, mode: 'a')
        user_pref("calendar.list.sortOrder", "fake-calendar cached plain");
        user_pref("calendar.registry.cached.cache.enabled", true);
        user_pref("calendar.registry.cached.name", "Töissä");
        user_pref("calendar.registry.cached.type", "caldav");
        user_pref("calendar.registry.cached.uri", "https://dav.example.com/work/");
        user_pref("calendar.registry.plain.cache.enabled", false);
        user_pref("calendar.registry.plain.name", "Family \\"us\\"");
        user_pref("calendar.registry.plain.type", "caldav");
        user_pref("calendar.registry.plain.uri", "https://dav.example.com/us/");
        user_pref("calendar.registry.addon.name", "Always cached by its add-on");
        user_pref("calendar.registry.addon.type", "ext-calendar");
        user_pref("calendar.registry.addon.uri", "https://example.com/addon/");
        user_pref("calendar.registry.off.name", "Switched off");
        user_pref("calendar.registry.off.type", "ics");
        user_pref("calendar.registry.off.uri", "https://example.com/off.ics");
        user_pref("calendar.registry.off.disabled", true);
        user_pref("calendar.registry.failed.name", "Switched off by Thunderbird");
        user_pref("calendar.registry.failed.type", "caldav");
        user_pref("calendar.registry.failed.uri", "https://dav.example.com/failed/");
        user_pref("calendar.registry.failed.disabled", "true");
        user_pref("calendar.registry.nameless.type", "ics");
        user_pref("calendar.registry.nameless.uri", "https://example.com/a.ics");
        user_pref("calendar.registry.leftover.refreshInterval", "30");
        user_pref("calendar.registry.typeless.uri", "https://example.com/b.ics");
        user_pref("calendar.registry.nowhere.type", "caldav");
        user_pref("calendar.registry.nowhere.uri", "");
      JS
      fake.event(id: 'a', title: 'A', start: ten)
      %w[cached addon].each_with_index { |cal_id, i| insert_event(fake, cal_id, 'B', ten + 1 + i, cal_id:) }
      page = cal.search(after: ten, limit: 9)
      names = ['Home', 'Töissä', 'Always cached by its add-on']
      unsearched = [['Family "us"', :not_stored], ['Switched off by Thunderbird', :switched_off],
                    ['nameless', :not_stored]]
      assert_equal [names, unsearched], [page.hits.map(&:calendar), pairs(page.unsearched_calendars)]
      assert_equal page.unsearched_calendars, cal.unsearched_calendars
      assert_equal(names, page.hits.map { cal.read(_1.id).calendar })
      assert_equal unsearched, pairs(cal.search(query: 'nothing', limit: 9).unsearched_calendars)
      # One without a name that has its events on disk.
      insert_event(fake, 'n', 'Nameless', ten, cal_id: 'nameless')
      assert_equal 'nameless', cal.search(query: 'nameless', limit: 9).hits.first.calendar
      assert_equal unsearched.first(2), pairs(cal.unsearched_calendars)
    end
  end

  it 'lists the calendars that no search sees without a search, also when there are no events' do
    with_fake do |fake, cal|
      assert_empty cal.unsearched_calendars
      register(fake, 'work', type: 'caldav')
      assert_equal [Calendar::Unsearched.new(name: 'work', reason: :not_stored)], cal.unsearched_calendars
      # Off, and not on disk either; then on again.
      register(fake, 'work', type: 'caldav', disabled: 'true', 'auto-enabled': 'true')
      assert_equal [['work', :switched_off]], pairs(cal.unsearched_calendars)
      register(fake, 'work', type: 'caldav', disabled: false, 'auto-enabled': false)
      assert_equal [['work', :not_stored]], pairs(cal.unsearched_calendars)
      register(fake, 'work', type: 'caldav', 'cache.enabled': true)
      assert_empty cal.unsearched_calendars
    end
  end

  it 'lists calendars of the same name once for each reason' do
    with_fake do |fake, cal|
      %i[not_stored switched_off not_stored switched_off].each { fake.unsearched_calendar('Family', reason: _1) }
      both = [['Family', :not_stored], ['Family', :switched_off]]
      assert_equal both, pairs(cal.unsearched_calendars)
      assert_equal both, pairs(cal.search(limit: 9).unsearched_calendars)
    end
  end

  it "finds nothing in a calendar that Thunderbird doesn't show" do
    ten = Time.utc(2027, 1, 5, 10)
    with_fake do |fake, cal|
      fake.event(id: 'a', title: 'Dinner after a team call', start: ten)
      register(fake, 'off')
      # As Thunderbird writes it, by the user's choice and after a failure; the last is
      # left of a calendar that is gone.
      [{ disabled: true }, { disabled: 'true' }, { uri: '' }].each_with_index do |prefs, i|
        uid = "e#{i}"
        insert_event(fake, uid, 'Team dinner', ten, cal_id: 'off')
        register(fake, 'off', disabled: false)
        assert_equal ['off', i + 2], [cal.read("off/#{uid}").calendar, cal.event_count]
        assert_equal ['Team dinner'], cal.search(query: 'team dinner', limit: 9).hits.map(&:title).uniq

        register(fake, 'off', **prefs)
        # Nor does its better match hide the other, or count as more.
        [{ query: 'team dinner' }, { after: ten }, {}].each do |args|
          page = cal.search(limit: 1, **args)
          assert_equal [['a'], false], [page.hits.map { bare(_1) }, page.more?], [prefs, args].inspect
        end
        assert_equal [nil, 1], [cal.read("off/#{uid}"), cal.event_count]
      end

      insert_event(fake, 'gone', 'Team dinner', ten, cal_id: 'removed')
      assert_equal(['a'], cal.search(limit: 9).hits.map { bare(_1) })
      assert_nil cal.read('removed/gone')
    end
  end

  it 'names a calendar that Thunderbird switched off by itself, though its events are on disk' do
    ten = Time.utc(2027, 1, 5, 10)
    with_fake do |fake, cal|
      insert_event(fake, 'e', 'Meeting', ten, cal_id: 'work')
      # A failed login, an address that is gone, a missing add-on; then by the user.
      off = [['work', :switched_off]]
      [[{ disabled: 'true', 'auto-enabled': 'true' }, off], [{ disabled: 'true' }, off],
       [{ disabled: true, 'auto-enabled': true }, off], [{ disabled: true }, []]].each do |prefs, unsearched|
        [{ type: 'storage' }, { type: 'caldav', 'cache.enabled': true }, { type: 'ext-calendar' }].each do |kind|
          register(fake, 'work', **kind, disabled: false, 'auto-enabled': false)
          page = cal.search(limit: 9)
          assert_equal [['work'], []], [page.hits.map(&:calendar), page.unsearched_calendars], kind.inspect

          register(fake, 'work', **kind, **prefs)
          page = cal.search(limit: 9)
          assert_equal [[], unsearched], [page.hits, pairs(page.unsearched_calendars)], [kind, prefs].inspect
        end
      end
    end
  end

  it 'says that prefs.js is missing, rather than find nothing' do
    with_fake do |fake, cal|
      id = fake.event(title: 'Meeting', start: Time.utc(2027, 1, 5, 10))
      File.delete(fake.profile.prefs_path)
      [-> { cal.search(limit: 9) }, -> { cal.read(id) }, -> { cal.event_count },
       -> { cal.unsearched_calendars }].each do |query|
        assert_equal "can't tell which calendars Thunderbird shows: #{fake.profile.prefs_path} is missing.",
                     assert_raises(ThunderbirdDesktop::ProfileError, &query).message
      end
    end
  end

  it 'lists a series to the end of a long range, the earliest first' do
    first = Time.utc(2018, 1, 1, 9)
    with_fake do |fake, cal|
      fake.event(id: 'w', title: 'Weekly', start: first, repeats: 'FREQ=WEEKLY')
      fake.event(id: 'one', title: 'Once', start: Time.utc(2025, 6, 2))
      range = { after: Time.utc(2020, 1, 1), before: Time.utc(2026, 1, 10) }
      all = cal.search(query: '', limit: 1000, **range).hits
      assert_equal [315, Time.utc(2020, 1, 6, 9), Time.utc(2026, 1, 5, 9)], [all.size, all.first.start, all.last.start]
      assert_equal all.first(3), cal.search(query: '', limit: 3, **range).hits
      assert_equal all.last(200), cal.search(query: '', limit: 1000, **range, after: all[-200].start).hits
    end
  end
end
