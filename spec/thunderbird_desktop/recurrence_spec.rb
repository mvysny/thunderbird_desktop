# frozen_string_literal: true

describe ThunderbirdDesktop::Recurrence do
  Recurrence = ThunderbirdDesktop::Recurrence

  def starts(start:, tz:, lines:, after:, before:, overridden: Set.new)
    Recurrence.new(start:, tz:, lines:, overridden:).starts(after:, before:)
  end

  it 'expands a weekly rule on the local weekday, DTSTART first even off-rule' do
    # The testbed's standup: DTSTART a Sunday, BYDAY Mon/Wed/Fri, 09:00 Helsinki.
    got = starts(start: Time.utc(2026, 11, 8, 7), tz: 'Europe/Helsinki',
                 lines: ["RRULE:FREQ=WEEKLY;BYDAY=MO,WE,FR\r\n"],
                 after: Time.utc(2026, 11, 7), before: Time.utc(2026, 11, 13, 21, 59, 59))
    assert_equal [8, 9, 11, 13].map { |d| Time.utc(2026, 11, d, 7) }, got
  end

  it 'keeps the wall-clock time across a DST change' do
    # 09:00 Helsinki is 06:00 UTC in summer time, 07:00 UTC after 25 Oct 2026.
    got = starts(start: Time.utc(2026, 6, 1, 6), tz: 'Europe/Helsinki', lines: ['RRULE:FREQ=WEEKLY;BYDAY=MO'],
                 after: Time.utc(2026, 10, 15), before: Time.utc(2026, 10, 31))
    assert_equal [Time.utc(2026, 10, 19, 6), Time.utc(2026, 10, 26, 7)], got
  end

  it "expands a series in a zone that goes by Outlook's name, across a DST change" do
    # 14:00 in Budapest: 12:00 UTC in summer time, 13:00 UTC after 25 Oct 2026.
    got = starts(start: Time.utc(2026, 10, 20, 12), tz: 'Central Europe Standard Time',
                 lines: ['RRULE:FREQ=WEEKLY;COUNT=4', 'EXDATE;TZID=W. Europe Standard Time:20261103T140000'],
                 after: Time.utc(2026, 10, 1), before: Time.utc(2026, 12, 1))
    assert_equal [Time.utc(2026, 10, 20, 12), Time.utc(2026, 10, 27, 13), Time.utc(2026, 11, 10, 13)], got
  end

  it 'drops EXDATEs and occurrences stored as their own rows' do
    got = starts(start: Time.utc(2026, 6, 1, 6), tz: 'Europe/Helsinki',
                 lines: ['RRULE:FREQ=WEEKLY;BYDAY=MO', 'EXDATE;TZID=Europe/Helsinki:20261019T090000'],
                 overridden: Set[Time.utc(2026, 10, 26, 7).to_i],
                 after: Time.utc(2026, 10, 10), before: Time.utc(2026, 11, 4))
    assert_equal [Time.utc(2026, 10, 12, 6), Time.utc(2026, 11, 2, 7)], got
  end

  it 'expands an all-day rule and includes the whole day of a DATE UNTIL' do
    got = starts(start: Time.utc(2026, 11, 5), tz: 'floating',
                 lines: ['RRULE:FREQ=MONTHLY;BYMONTHDAY=5;UNTIL=20270205'],
                 after: Time.utc(2026, 12, 1), before: nil)
    assert_equal [Time.utc(2026, 12, 5), Time.utc(2027, 1, 5), Time.utc(2027, 2, 5)], got
  end

  it "reads UTC and other-zone dates in the event's own zone" do
    # 10:00 New York: 15:00 UTC until US DST starts on 8 Mar 2026, 14:00 after.
    got = starts(start: Time.utc(2026, 1, 5, 15), tz: 'America/New_York',
                 lines: ['RRULE:FREQ=WEEKLY;UNTIL=20260330T150000Z', 'EXDATE:20260309T140000Z',
                         'RDATE;TZID=Europe/Helsinki:20260402T170000'],
                 after: Time.utc(2026, 3, 1), before: Time.utc(2026, 4, 30))
    assert_equal [Time.utc(2026, 3, 2, 15), Time.utc(2026, 3, 16, 14), Time.utc(2026, 3, 23, 14),
                  Time.utc(2026, 3, 30, 14), Time.utc(2026, 4, 2, 14)], got
  end

  it 'expands a window of any length, and MAX_SPAN of one with a single bound' do
    years = lambda do |after, before|
      starts(start: Time.utc(2020, 1, 1), tz: 'floating', lines: ['RRULE:FREQ=YEARLY'],
             after: after && Time.utc(after, 1, 1), before: before && Time.utc(before, 1, 1)).map(&:year)
    end
    assert_equal (2026..2040).to_a, years[2026, 2040]
    assert_equal (2020..2029).to_a, years[1, 2029], 'nothing before the series'
    assert_equal [], years[2001, 2019]
    assert_equal [2026, 2027, 2028], years[2026, nil] # 731 days reach 2028-01-01
    assert_equal [2038, 2039, 2040], years[nil, 2040]
    assert_equal 2120, years[2020, 9999].last, 'a hundred years, not eight thousand'
  end

  it 'loses no date between two spans, whatever fraction of a second they begin at' do
    [0, 0.5].each do |fraction|
      got = starts(start: Time.utc(2026, 1, 1), tz: 'UTC', lines: ["RRULE:FREQ=DAILY;BYHOUR=#{(0..23).to_a.join(',')}"],
                   after: Time.utc(2026, 1, 1) + fraction, before: Time.utc(2028, 3, 1))
      assert_equal [3600], got.each_cons(2).map { |a, b| (b - a).to_i }.uniq
      assert_equal Time.utc(2028, 3, 1), got.last
    end
  end

  it 'stops at a limit, and counts a COUNT once however long the window' do
    hours = (0..23).to_a.join(',')
    series = lambda do |rule|
      Recurrence.new(start: Time.utc(2000, 1, 1), tz: 'UTC', lines: ["RRULE:#{rule}"],
                     overridden: Set[Time.utc(2000, 1, 1).to_i])
    end
    began = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    window = { after: Time.utc(2000, 1, 1), before: Time.utc(2090, 1, 1) }
    assert_equal [1, 2, 3].map { Time.utc(2000, 1, 1, _1) },
                 series["FREQ=DAILY;BYHOUR=#{hours}"].starts(**window, limit: 3)
    assert_equal 199, series['FREQ=MONTHLY;BYDAY=SA;BYSETPOS=1;COUNT=200'].starts(**window).size
    # Ninety years of the first take 30 s.
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - began, :<, 10
  end

  it 'finds what is still under way, without counting what is over towards the limit' do
    series = Recurrence.new(start: Time.utc(2027, 1, 4, 20), tz: 'Europe/Helsinki', lines: ['RRULE:FREQ=DAILY'],
                            overridden: Set.new)
    nights = ->(after) { series.starts(after:, before: after + (5 * 86_400), limit: 2, lasting: 8 * 3600) }
    assert_equal [Time.utc(2027, 10, 30, 19), Time.utc(2027, 10, 31, 20)], nights[Time.utc(2027, 10, 31, 3, 59, 59)]
    assert_equal [Time.utc(2027, 10, 31, 20), Time.utc(2027, 11, 1, 20)], nights[Time.utc(2027, 10, 31, 4)]
    assert_equal Time.utc(2027, 10, 31, 4), series.finish(Time.utc(2027, 10, 30, 19), 8 * 3600)
  end

  it 'expands a rule falling several times a day, up to hourly' do
    day = { start: Time.utc(2026, 1, 1, 8), tz: 'UTC', after: Time.utc(2026, 1, 2),
            before: Time.utc(2026, 1, 2, 23, 59) }
    assert_equal([8, 14, 20].map { |h| Time.utc(2026, 1, 2, h) },
                 starts(lines: ['RRULE:FREQ=DAILY;BYHOUR=8,14,20'], **day))
    hours = (0..23).to_a.join(',')
    assert_equal 24, starts(lines: ["RRULE:FREQ=DAILY;BYHOUR=#{hours}"], **day).size

    ["RRULE:FREQ=DAILY;BYHOUR=#{hours};BYMINUTE=0,30",
     "RRULE:FREQ=DAILY;BYMINUTE=#{(0..59).to_a.join(',')}"].each do |line|
      assert_raises(Recurrence::Unexpandable, line) { starts(lines: [line], **day) }
    end
    assert_raises(Recurrence::Unexpandable, 'two rules together') do
      starts(lines: ["RRULE:FREQ=DAILY;BYHOUR=#{hours}", 'RRULE:FREQ=DAILY;BYMINUTE=30'], **day)
    end
  end

  # A stranger's invitation can carry the rule, and ice_cube has no loop guard.
  it 'refuses what it cannot bound or read' do
    ['RRULE:FREQ=SECONDLY', 'RRULE:FREQ=DAILY;COUNT=5000', 'RRULE:FREQ=WEEKLY;BYDAY=XX',
     'EXRULE:FREQ=WEEKLY', 'EXDATE:tomorrow', 'EXDATE:20261399', 'RDATE:20260102T990000'].each do |line|
      assert_raises(Recurrence::Unexpandable, line) do
        starts(start: Time.utc(2026, 1, 1), tz: 'UTC', lines: [line], after: Time.utc(2026, 1, 1), before: nil)
      end
    end
    assert_raises(Recurrence::Unexpandable) do
      Recurrence.new(start: Time.utc(2026, 1, 1), tz: 'Mars/Olympus', lines: [], overridden: Set.new)
    end
  end

  # The dates of a rule at 09:00 UTC, in 2026-10 to 2028-10.
  def days(rule, first)
    starts(start: Time.utc(*first, 9), tz: 'UTC', lines: ["RRULE:#{rule}"], after: Time.utc(2026, 10, 1),
           before: Time.utc(2028, 9, 30)).map { _1.strftime('%F') }
  end

  it 'picks the dates BYSETPOS names out of each month or year' do
    weekday = 'BYDAY=MO,TU,WE,TH,FR'
    assert_equal %w[2026-11-02 2026-12-01 2027-01-01],
                 days("FREQ=MONTHLY;#{weekday};BYSETPOS=1", [2026, 11, 2]).first(3)
    assert_equal %w[2026-10-30 2026-12-31 2027-02-26],
                 days("FREQ=MONTHLY;INTERVAL=2;#{weekday};BYSETPOS=-1", [2026, 10, 30]).first(3)
    assert_equal %w[2026-11-02 2026-12-01], days("FREQ=MONTHLY;#{weekday};BYSETPOS=1;UNTIL=20261231", [2026, 11, 2])
    assert_equal %w[2026-12-31 2027-12-31], days("FREQ=YEARLY;#{weekday};BYSETPOS=-1", [2026, 12, 31])
    # Counted from DTSTART: August's first weekday is before it, and the first three are before the window.
    assert_equal %w[2026-10-01 2026-10-30 2026-11-02],
                 days("FREQ=MONTHLY;#{weekday};BYSETPOS=1,-1;COUNT=6", [2026, 8, 31])
  end

  it 'reads a rule that leaves parts out as RFC 5545 does' do
    assert_equal %w[2026-11-07 2026-11-08 2026-11-21 2026-11-22],
                 days('FREQ=WEEKLY;INTERVAL=2;BYDAY=SA,SU;COUNT=4', [2026, 11, 7]), 'weeks begin on Monday'
    assert_equal %w[2026-10-31 2026-12-31 2027-01-31 2027-03-31], days('FREQ=MONTHLY', [2026, 10, 31]).first(4)
    assert_equal %w[2028-02-29], days('FREQ=YEARLY', [2024, 2, 29])
    assert_equal %w[2026-11-15 2026-12-15 2027-01-15], days('FREQ=YEARLY;BYMONTHDAY=15', [2026, 11, 15]).first(3)
    assert_equal 100, days('FREQ=YEARLY;BYDAY=MO', [2026, 11, 2]).size
    assert_equal %w[2026-11-02 2027-01-04], days('FREQ=YEARLY;BYDAY=1MO;BYMONTH=1,11', [2026, 11, 2]).first(2)
  end

  it 'moves an occurrence on a day its zone skipped to the next, once' do
    # Samoa went from 29 to 31 December 2011.
    got = starts(start: Time.utc(2011, 12, 28, 19), tz: 'Pacific/Apia', lines: ['RRULE:FREQ=DAILY;COUNT=4'],
                 after: Time.utc(2011, 12, 1), before: Time.utc(2012, 1, 31))
    assert_equal [28, 29, 30].map { |d| Time.utc(2011, 12, d, 19) }, got
  end

  it 'bounds the dates of all its BYSETPOS rules together' do
    rule = 'RRULE:FREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR,SA,SU;BYSETPOS=1;COUNT=100'
    window = { start: Time.utc(2010, 1, 1), tz: 'UTC', after: Time.utc(2018, 4, 1), before: Time.utc(2018, 4, 30) }
    assert_equal [Time.utc(2018, 4, 1)], starts(lines: [rule], **window)
    assert_raises(Recurrence::Unexpandable) { starts(lines: [rule] * 2, **window) }
  end

  it 'refuses a BYSETPOS or a yearly weekday it would get wrong' do
    all = 'BYDAY=MO,TU,WE,TH,FR,SA,SU'
    ['FREQ=WEEKLY;BYDAY=MO,TU;BYSETPOS=1', 'FREQ=MONTHLY;BYDAY=MO;BYHOUR=8,9;BYSETPOS=1', 'FREQ=YEARLY;BYDAY=1MO',
     'FREQ=MONTHLY;BYDAY=MO;BYSETPOS=x', "FREQ=MONTHLY;#{all};BYSETPOS=1;COUNT=1000"].each do |rule|
      assert_raises(Recurrence::Unexpandable, rule) { days(rule, [1900, 1, 1]) }
    end
  end
end
