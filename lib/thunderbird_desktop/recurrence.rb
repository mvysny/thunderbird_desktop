# frozen_string_literal: true

require 'date'
require 'ice_cube'
require 'tzinfo'

module ThunderbirdDesktop
  # The start instants of one recurring series inside a search window.
  # Thunderbird stores a series as one master row dated at its *first*
  # occurrence plus its raw +cal_recurrence+ lines, so a date search must
  # expand them:
  #
  #   rec = Recurrence.new(start: Time.utc(2026, 11, 9, 7), tz: 'Europe/Helsinki',
  #                        lines: ['RRULE:FREQ=WEEKLY;BYDAY=MO,WE,FR'], overridden: Set.new)
  #   rec.starts(after: Time.utc(2026, 11, 16), before: Time.utc(2026, 11, 20, 22))
  #   # => [2026-11-16 07:00 UTC, 2026-11-18 07:00 UTC, 2026-11-20 07:00 UTC]  — 09:00 Helsinki each
  #
  # DTSTART is always the first occurrence, even when the rule doesn't
  # match it (libical's reading of RFC 5545, so Thunderbird's). +EXDATE+
  # drops a date, +RDATE+ adds one, and a start in +overridden+ — an edited
  # occurrence Thunderbird stores as its own row — is left to that row.
  #
  # == Implementation details
  #
  # Expansion runs on the event's *wall clock*: its local time rewritten as
  # if it were UTC, where there is no DST, so ice_cube keeps a 09:00 meeting
  # at 09:00 and matches +BYDAY+ on the local weekday. Each date then goes
  # back through the event's zone to an instant. ice_cube's own iCal reader
  # drops +TZID+, so only the RRULE value goes through it; +UNTIL+, +EXDATE+
  # and +RDATE+ are parsed here. It ignores +BYSETPOS+, which is applied here
  # ({#positioned}), and departs from RFC 5545 where a rule leaves a part out,
  # so {#complete} fills those in.
  #
  # A stranger's invitation can write a rule into the calendar, and ice_cube
  # has no loop guard: a +COUNT+ rule walks from DTSTART whatever the window,
  # and an +HOURLY+ or finer one yields a date per step, as does a +DAILY+ one
  # that lists every +BYHOUR+ and +BYMINUTE+. So only +DAILY+ and coarser rules
  # expand, at most {MAX_PER_DAY} times a day, and +COUNT+ stops at {MAX_COUNT};
  # past those, {Unexpandable}. A window is expanded {MAX_SPAN} at a time, so that
  # a limit ends the walk of a dense series early.
  #
  # Immutable.
  #
  # @api private
  class Recurrence
    # Raised for a series this class won't expand: a rule part, zone or date
    # it can't read, or one past the guards. The message says which, but never
    # quotes it: {Calendar} logs the message, and an invitation's sender wrote the
    # value.
    class Unexpandable < Error; end

    # @return [Array<String>] the +FREQ+ values that expand.
    FREQUENCIES = %w[DAILY WEEKLY MONTHLY YEARLY].freeze

    # @return [Integer] the largest +COUNT+ that expands; a 0.2 s walk at
    #   100,000, so well below.
    MAX_COUNT = 1000

    # @return [Integer] the most times a day a series may fall on, all its rules
    #   together; hourly over {MAX_SPAN} is a 0.4 s walk.
    MAX_PER_DAY = 24

    # @return [Integer] seconds: the longest window expanded at once, and how far
    #   one with a single bound reaches: two years.
    MAX_SPAN = 731 * 86_400

    # @return [Integer] how many times {MAX_SPAN} past the series' start a window
    #   may reach, a hundred years.
    MAX_SPANS = 50

    # @return [Integer] the most dates a series' +BYSETPOS+ rules may choose from,
    #   all together; ice_cube takes 0.2 s for them.
    MAX_CANDIDATES = 5000

    # A +BYSETPOS+ rule, +FREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=1+ being the
    # first weekday of each month.
    #
    # @!attribute [r] parts
    #   @return [Hash{String => String}] the RRULE's, for the dates to choose from
    # @!attribute [r] positions
    #   @return [Array<Integer>] which of a period's dates, from 1, or from -1 backwards
    # @!attribute [r] yearly
    #   @return [Boolean] whether the period is a year, else a month
    # @!attribute [r] count
    #   @return [Integer, nil] its +COUNT+
    # @!attribute [r] last
    #   @return [Time, nil] its +UNTIL+, a wall clock
    class Positioned < Data.define(:parts, :positions, :yearly, :count, :last); end

    # @return [Integer] seconds of slack each side of the wall-clock window,
    #   covering any zone's offset; the exact bounds are applied after.
    SLACK = 86_400

    # @param start [Time] the master row's start instant (DTSTART).
    # @param tz [String] its +event_start_tz+: an Olson name, one of {WindowsZones},
    #   +floating+, +UTC+ or +GMT+0300+.
    # @param lines [Array<String>] its +cal_recurrence.icalString+ rows.
    # @param overridden [Set<Integer>] epoch seconds of the occurrences
    #   stored as their own rows (their +recurrence_id+).
    # @raise [Unexpandable]
    def initialize(start:, tz:, lines:, overridden:)
      @tz = tz.to_s
      @zone = zone(@tz)
      @start = wall_of(start, @zone)
      @overridden = overridden
      @rules = []
      @positioned = []
      @exdates = Set.new
      @exdays = Set.new
      @rdates = []
      @per_day = 0
      @counted = true
      lines.each { |raw| read_line(raw) }
    end

    # @param after [Time, nil] inclusive lower bound.
    # @param before [Time, nil] inclusive upper bound; at least one of the two.
    #   Without the other, the window is {MAX_SPAN} long.
    # @param limit [Integer, nil] only that many, the earliest.
    # @param lasting [Numeric] how many seconds the series' event takes; with it,
    #   those are found too that start before +after+ and {#finish} past it.
    # @return [Array<Time>] UTC start instants, ascending.
    def starts(after:, before:, limit: nil, lasting: 0)
      # The slack is for a night that a clock change makes longer.
      from, to = window(after && lasting.positive? ? after - lasting - SLACK : after, before)
      found = []
      while from <= to
        upto = @counted ? to : [to, from + MAX_SPAN].min
        found |= expand(from, upto).select { |t| after.nil? || t >= after || finish(t, lasting) > after }
        break if upto == to || (limit && found.size >= limit)

        from = upto
      end
      limit ? found.first(limit) : found
    end

    # When an occurrence ends, by the clock on the wall as Thunderbird has it: a
    # shift from 22:00 to 06:00 ends at 06:00 also on the night the clocks change.
    #
    # @param start [Time] one of {#starts}.
    # @param lasting [Numeric] how many seconds the series' event takes.
    # @return [Time] in UTC.
    def finish(start, lasting) = instant_of(wall_of(start, @zone) + lasting, @zone)

    private

    # @param from [Time]
    # @param to [Time]
    # @return [Array<Time>] as {#starts}.
    def expand(from, to)
      schedule = IceCube::Schedule.new(@start)
      @rules.each { |rule| schedule.add_recurrence_rule(rule) }
      wall_from = wall_of(from, @zone) - SLACK
      wall_to = wall_of(to, @zone) + SLACK
      walls = schedule.occurrences_between(wall_from, wall_to).map { |occurrence| Time.at(occurrence.to_i).utc }
      seen = 0
      walls.concat(@positioned.flat_map do |set|
        positioned(set, wall_from, wall_to) do |size|
          raise Unexpandable, "BYSETPOS over #{MAX_CANDIDATES} dates" if (seen += size) > MAX_CANDIDATES
        end
      end)
      walls = (walls + [@start] + @rdates).uniq.reject { |w| @exdates.include?(w) || @exdays.include?(w.to_date) }
      walls.map { |w| instant_of(w, @zone) }.uniq
           .select { |t| t.between?(from, to) && !@overridden.include?(t.to_i) }
           .sort
    end

    # @param after [Time, nil]
    # @param before [Time, nil]
    # @return [Array(Time, Time)] without the years before the series.
    def window(after, before)
      raise ArgumentError, 'a window needs after or before' unless after || before
      return [before - MAX_SPAN, before] unless after
      return [after, after + MAX_SPAN] unless before

      first = instant_of([@start, *@rdates].min, @zone)
      from = [after, first].max
      [from, [before, from + (MAX_SPANS * MAX_SPAN)].min]
    end

    # @param raw [String] one +cal_recurrence+ content line.
    # @return [void]
    def read_line(raw)
      line = IcalLine.parse(raw.to_s.strip)
      case line.name
      when 'RRULE' then read_rule(line.value)
      when 'EXDATE'
        dates(line).each { |kind, wall| kind == :date ? @exdays << wall.to_date : @exdates << wall }
      when 'RDATE' then @rdates.concat(dates(line).map(&:last))
      else raise Unexpandable, 'a line other than RRULE, EXDATE and RDATE'
      end
    end

    # @param value [String] an RRULE value, e.g. +"FREQ=WEEKLY;UNTIL=20270101T000000Z"+.
    # @return [void]
    def read_rule(value)
      parts = value.split(';').to_h { |part| part.split('=', 2).then { |k, v| [k.to_s.upcase, v.to_s] } }
      raise Unexpandable, "FREQ is none of #{FREQUENCIES.join(', ')}" unless FREQUENCIES.include?(parts['FREQ'])
      raise Unexpandable, "COUNT over #{MAX_COUNT}" if parts['COUNT'].to_i > MAX_COUNT

      # With a COUNT on every rule, there is no end to a long window's walk but that.
      @counted &&= parts.key?('COUNT')
      @per_day += parts.values_at('BYHOUR', 'BYMINUTE', 'BYSECOND').compact
                       .map { |list| list.split(',').size }.reduce(1, :*)
      raise Unexpandable, "over #{MAX_PER_DAY} times a day" if @per_day > MAX_PER_DAY

      kind, last = date(parts.delete('UNTIL'), {}) if parts['UNTIL']
      last += 86_399 if kind == :date # it includes its whole day
      parts = complete(parts)
      return @positioned << by_position(parts, last) if parts['BYSETPOS']

      rule = ice_rule(parts)
      @rules << (last ? rule.until(last) : rule)
    rescue ArgumentError, NoMethodError
      raise Unexpandable, 'unreadable RRULE'
    end

    # @param parts [Hash{String => String}]
    # @return [IceCube::Rule]
    def ice_rule(parts) = IceCube::Rule.from_ical(parts.map { |k, v| "#{k}=#{v}" }.join(';'))

    # Spells out what a rule leaves to DTSTART or to a default, where ice_cube 0.17
    # reads it otherwise than RFC 5545: its weeks begin on Sunday, it moves the
    # 31st to the end of a shorter month, and it keeps a yearly rule in DTSTART's
    # month.
    #
    #   complete('FREQ' => 'MONTHLY')                      # => +BYMONTHDAY=31, for a DTSTART on a 31st
    #   complete('FREQ' => 'YEARLY', 'BYMONTHDAY' => '15') # => +BYMONTH=1,2,…,12
    #
    # @param parts [Hash{String => String}]
    # @return [Hash{String => String}]
    def complete(parts)
      by_day = parts.key?('BYDAY') || parts.key?('BYMONTHDAY')
      day = { 'BYMONTHDAY' => @start.day.to_s }
      case parts['FREQ']
      when 'WEEKLY' then { 'WKST' => 'MO' }.merge(parts)
      when 'MONTHLY' then by_day ? parts : parts.merge(day)
      when 'YEARLY'
        return parts if parts.key?('BYYEARDAY')
        return { 'BYMONTH' => @start.month.to_s, **day }.merge(parts) unless by_day
        return parts if parts.key?('BYMONTH')
        # ice_cube counts within the month only.
        raise Unexpandable, 'the nth weekday of a year' if parts['BYDAY'].to_s.match?(/\d/)

        parts.merge('BYMONTH' => (1..12).to_a.join(','))
      else parts
      end
    end

    # @param parts [Hash{String => String}] {#complete}.
    # @param last [Time, nil]
    # @return [Positioned]
    def by_position(parts, last)
      if !%w[MONTHLY YEARLY].include?(parts['FREQ']) || %w[BYHOUR BYMINUTE BYSECOND].any? { |part| parts.key?(part) }
        raise Unexpandable, 'BYSETPOS other than for days of a month or year'
      end

      positions = parts['BYSETPOS'].split(',').map { |position| Integer(position, 10) }
      ice_rule(parts) # raises now for what it can't read
      Positioned.new(parts: parts.except('BYSETPOS', 'COUNT'), positions:, yearly: parts['FREQ'] == 'YEARLY',
                     count: parts['COUNT']&.to_i, last:)
    end

    # The dates a {Positioned} rule picks. It chooses from whole periods, so also
    # from the days before DTSTART in its month, and those after the window.
    #
    # @param set [Positioned]
    # @param from [Time] a wall clock, as +to+.
    # @param to [Time]
    # @return [Array<Time>] wall clocks from DTSTART on, a few outside the window
    #   included.
    # @yieldparam size [Integer] how many dates the next period has, before it
    #   picks from them; the caller raises to stop it.
    # @yieldreturn [void]
    def positioned(set, from, to)
      first = period(set, @start)
      schedule = IceCube::Schedule.new(first)
      last = period(set, to, 1) - 1
      schedule.add_recurrence_rule(ice_rule(set.parts).until(last))
      # A COUNT counts from DTSTART, wherever the window is.
      dates = if set.count then schedule.all_occurrences_enumerator
              else schedule.occurrences_between([first, period(set, from)].max, last)
              end
      picked = []
      dates.lazy.map { |date| Time.at(date.to_i).utc }.slice_when { |a, b| period(set, a) != period(set, b) }
           .each do |choice|
        yield choice.size
        picked.concat(pick(set, choice))
        break if set.count && picked.size >= set.count
      end
      set.count ? picked.first(set.count) : picked
    end

    # @param set [Positioned]
    # @param choice [Array<Time>] every date of one period, ascending.
    # @return [Array<Time>]
    def pick(set, choice)
      set.positions.reject(&:zero?).filter_map { |n| choice[n.positive? ? n - 1 : n] }.uniq.sort
         .select { |wall| wall >= @start && (set.last.nil? || wall <= set.last) }
    end

    # @param set [Positioned]
    # @param wall [Time]
    # @param ahead [Integer] how many periods later.
    # @return [Time] the first day of +wall+'s month or year, at DTSTART's time.
    def period(set, wall, ahead = 0)
      date = set.yearly ? Date.new(wall.year + ahead, 1, 1) : Date.new(wall.year, wall.month, 1) >> ahead
      Time.utc(date.year, date.month, 1, @start.hour, @start.min, @start.sec)
    end

    # @param line [IcalLine::Parsed] an +EXDATE+ or +RDATE+ line.
    # @return [Array<Array(Symbol, Time)>] +[:date | :time, wall]+ per value.
    def dates(line)
      # A PERIOD counts by its start.
      line.value.split(',').map { |value| date(value.split('/').first.to_s, line.params) }
    end

    # @param value [String] +20261118+, +20261118T090000+ or +20261118T070000Z+.
    # @param params [Hash{String => String}] the line's params (+TZID+).
    # @return [Array(Symbol, Time)] +:date+ or +:time+, and the wall clock in
    #   the event's zone.
    def date(value, params)
      m = value.strip.match(/\A(\d{4})(\d{2})(\d{2})(?:T(\d{2})(\d{2})(\d{2})(Z?))?\z/)
      raise Unexpandable, 'unreadable date' unless m

      y, mo, d, h, mi, s, utc = m.captures
      return [:date, Time.utc(y.to_i, mo.to_i, d.to_i)] unless h

      wall = Time.utc(y.to_i, mo.to_i, d.to_i, h.to_i, mi.to_i, s.to_i)
      return [:time, wall_of(wall, @zone)] if utc == 'Z'

      tzid = params['TZID']
      return [:time, wall] if tzid.nil? || tzid == @tz

      [:time, wall_of(instant_of(wall, zone(tzid)), @zone)]
    rescue ArgumentError # Time.utc's, for a month 13 or an hour 99
      raise Unexpandable, 'unreadable date'
    end

    # @param name [String]
    # @return [TZInfo::Timezone, Integer, nil] an Olson zone, a fixed offset
    #   in seconds, or +nil+ for a UTC or floating time (stored as if UTC).
    def zone(name)
      case name
      when '', 'floating', 'UTC', 'Z' then nil
      when /\AGMT([+-])(\d{2})(\d{2})\z/ then (Regexp.last_match(1) == '-' ? -1 : 1) *
        ((Regexp.last_match(2).to_i * 3600) + (Regexp.last_match(3).to_i * 60))
      else TZInfo::Timezone.get(WindowsZones::OLSON.fetch(name, name))
      end
    rescue TZInfo::InvalidTimezoneIdentifier
      raise Unexpandable, 'unknown time zone'
    end

    # @param instant [Time]
    # @param zone [TZInfo::Timezone, Integer, nil]
    # @return [Time] the local time in +zone+, labelled UTC.
    def wall_of(instant, zone)
      case zone
      when nil then instant.getutc
      when Integer then Time.at(instant.to_i + zone).utc
      else
        local = zone.to_local(instant)
        Time.utc(local.year, local.month, local.day, local.hour, local.min, local.sec)
      end
    end

    # A local time the zone skipped (02:30 on a spring-forward night, or the
    # whole of 2011-12-30 in Samoa) moves on by as much, as RFC 5545 says; one
    # that happens twice takes the first.
    #
    # @param wall [Time] the local time in +zone+, labelled UTC.
    # @param zone [TZInfo::Timezone, Integer, nil]
    # @return [Time] the UTC instant.
    def instant_of(wall, zone)
      case zone
      when nil then wall
      when Integer then Time.at(wall.to_i - zone).utc
      else
        begin
          zone.local_to_utc(wall, &:first).utc
        rescue TZInfo::PeriodNotFound
          (zone.local_to_utc(wall - 86_400, &:first) + 86_400).utc # by the offset of the day before
        end
      end
    end
  end
end
