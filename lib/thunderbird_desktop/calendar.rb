# frozen_string_literal: true

require 'sqlite3'

module ThunderbirdDesktop
  # Calendar search + read over Thunderbird's +calendar-data+ stores
  # (+cache.sqlite+ for cached network/CalDAV calendars, +local.sqlite+ for
  # local "storage" calendars). Event fields are *normalized columns*, not
  # opaque ICS, so basic reads are a plain +SELECT+ — no ICS parser for the
  # common case. The exceptions are the guest list ({#attendees}) and a
  # series' recurrence ({Recurrence}), which Thunderbird keeps as raw
  # content lines.
  #
  #   cal = Calendar.new(profile:, cache_dir: dir)
  #   page = cal.search(query: 'standup', limit: 10)
  #   page.unsearched_calendars.map(&:name)   # => ["Family"], for the user to know
  #   cal.read(page.hits.first.id)
  #
  # Only what Thunderbird shows is found: no event of a calendar that is switched
  # off or removed, whose rows can still be in the store.
  #
  # Like {Gloda}, every query runs against {DatabaseSnapshot} copies,
  # refreshed when the source generation moves.
  #
  # == Time & all-day encoding
  #
  # +event_start+/+event_end+ are PRTime microseconds of the **UTC**
  # instant; the event's own zone is in +event_start_tz+/+event_end_tz+
  # (an Olson name, +floating+, +UTC+, a fixed +GMT±HHMM+, or what Outlook calls
  # it, see {WindowsZones}). All-day
  # events are +flags & 8+ (airtight — correlates 1:1 with a +floating+
  # zone and a midnight-aligned start) with an iCal *exclusive* DTEND
  # (a 1-day event spans exactly one day). {#search}/{#read} return the raw
  # UTC {Time}s + the tz string + an +all_day+ flag; presentation (local
  # display, all-day date rendering) is the caller's job.
  #
  # An all-day start is *floating*: its date's midnight labelled UTC, not an
  # instant. So a date bound or "today", a machine-local instant, dates a
  # timed event as is and an all-day one by its wall clock ({#floating}).
  #
  # == Edited occurrences
  #
  # An edited occurrence is a row of its own with a complete set of properties,
  # so a location it lacks was removed: never fill it in from the master.
  #
  # {#close} closes the snapshot connections.
  #
  # == Sharing
  #
  # Safe to share between threads, on {Gloda}'s terms and for its reasons — see that
  # class's +== Sharing+ for the contracts (lock spans the query,
  # {#close} needs no refcount, +cache_dir+ stays unshared). The
  # only difference is shape: this class has no +with_fresh_db+ seam, so the
  # guard sits on each public query instead of one chokepoint.
  class Calendar
    # @return [Integer] all-day bit in +cal_events.flags+.
    ALL_DAY_FLAG = 8

    # @return [Integer] +HAS_RECURRENCE+ bit in +cal_events.flags+ — set on
    #   the master row of any event with an RRULE/RDATE (Thunderbird's
    #   +CAL_ITEM_FLAG+, comm-central +calStorageHelpers.sys.mjs+). Airtight
    #   for the master, same as {ALL_DAY_FLAG}.
    RECURRENCE_FLAG = 16

    # @return [Integer] seconds.
    DAY = 86_400
    private_constant :DAY

    # One search result: a single event, or one occurrence of a series.
    #
    # @!attribute [r] id
    #   @return [String] what {Calendar#read} takes. It names the calendar, as an
    #     event can be in several, and of a series the one occurrence
    # @!attribute [r] calendar
    #   @return [String] the calendar's name in Thunderbird, e.g. +"Work"+
    # @!attribute [r] title
    #   @return [String, nil]
    # @!attribute [r] start
    #   @return [Time, nil] in UTC, see "Time & all-day encoding" above
    # @!attribute [r] finish
    #   @return [Time, nil] in UTC; exclusive, so an all-day event's is the
    #     midnight after its last day
    # @!attribute [r] start_tz
    #   @return [String, nil] the event's own zone
    # @!attribute [r] finish_tz
    #   @return [String, nil]
    # @!attribute [r] all_day
    #   @return [Boolean]
    # @!attribute [r] recurring
    #   @return [Boolean]
    # @!attribute [r] location
    #   @return [String, nil]
    class Hit < Data.define(:id, :calendar, :title, :start, :finish, :start_tz, :finish_tz, :all_day, :recurring,
                            :location)
      # @return [Boolean] whether it takes whole days, not hours.
      def all_day? = all_day

      # @return [Boolean] whether it belongs to a series.
      def recurring? = recurring
    end

    # A calendar that no search sees, and why, as the user has to do something else about
    # each:
    #
    #   { not_stored: 'turn on its Offline Support',
    #     switched_off: 'switch it on again, or bring back its add-on' }[calendar.reason]
    #
    # @!attribute [r] name
    #   @return [String] the calendar's name in Thunderbird, e.g. +"Family"+
    # @!attribute [r] reason
    #   @return [Symbol] +:not_stored+ when Thunderbird keeps its events in memory only,
    #     until the user turns on its Offline Support. An add-on's calendar that is always
    #     on disk can be listed so too, while it has no events. +:switched_off+ when
    #     Thunderbird switched it off by itself, for example after a failed login or
    #     another error from its server, or without its add-on. Only Thunderbird can
    #     switch the latter on, and does once the add-on is back. Either can turn
    #     +:not_stored+ once on, if its events aren't on disk
    class Unsearched < Data.define(:name, :reason)
    end

    # What a search found.
    #
    # @!attribute [r] hits
    #   @return [Array<Hit>] in the order {Calendar#search} tells
    # @!attribute [r] more
    #   @return [Boolean] see {#more?}
    # @!attribute [r] unsearched_calendars
    #   @return [Array<Unsearched>] {Calendar#unsearched_calendars}. On every page, so that
    #     a caller doesn't take "nothing found" for a free day
    class Page < Data.define(:hits, :more, :unsearched_calendars)
      # @return [Boolean] whether more matched than +limit+.
      def more? = more
    end

    # One event in full.
    #
    # @!attribute [r] id
    #   @return [String] {Hit#id}
    # @!attribute [r] calendar
    #   @return [String] {Hit#calendar}
    # @!attribute [r] title
    #   @return [String, nil]
    # @!attribute [r] start
    #   @return [Time, nil] {Hit#start}
    # @!attribute [r] finish
    #   @return [Time, nil] {Hit#finish}
    # @!attribute [r] start_tz
    #   @return [String, nil] {Hit#start_tz}
    # @!attribute [r] finish_tz
    #   @return [String, nil]
    # @!attribute [r] all_day
    #   @return [Boolean]
    # @!attribute [r] recurring
    #   @return [Boolean]
    # @!attribute [r] location
    #   @return [String, nil]
    # @!attribute [r] description
    #   @return [String, nil]
    # @!attribute [r] status
    #   @return [String, nil] iCalendar's, e.g. +"CONFIRMED"+
    # @!attribute [r] attendees
    #   @return [Array<IcalLine::Attendee>] the organizer first
    class Event < Data.define(*Hit.members, :description, :status, :attendees)
      # @return [Boolean] whether it takes whole days, not hours.
      def all_day? = all_day

      # @return [Boolean] whether it belongs to a series.
      def recurring? = recurring
    end

    # @return [Regexp] {Hit#id}: the calendar's id, the occurrence's original start in
    #   epoch seconds, the UID. The start is before the UID, as a stranger chose that
    #   and could make it end like one.
    ID = %r{\A([^/]*?)(?:@(-?\d{1,12}))?/(.*)\z}m
    private_constant :ID

    # @param profile [Profile] a store it doesn't have is left out until it does,
    #   as Thunderbird can create one at any time.
    # @param cache_dir [String] private 0700 dir for the snapshot copies.
    # @return [Calendar]
    def initialize(profile:, cache_dir:)
      @profile = profile
      @snapshots = [profile.calendar_cache_db, profile.calendar_local_db].to_h do |src|
        [src, DatabaseSnapshot.new(source: src, dir: File.join(cache_dir, File.basename(src, '.sqlite')))]
      end
      @conns = {}
      @lock = Mutex.new
    end

    # @return [Integer] the events that a search can find, across all stores. Zero
    #   can mean that no calendar could be searched; {#unsearched_calendars} lists
    #   those.
    # @raise [Busy] when Thunderbird is busy and a store has no copy yet.
    # @raise [ProfileError] without a +prefs.js+, which tells the calendars shown.
    # @raise [UnsupportedSchema]
    # @raise [UnreadableDatabase]
    def event_count
      with_fresh_dbs do |dbs|
        registry = CalendarRegistry.read(@profile)
        dbs.flat_map { |db| db.execute('SELECT cal_id, count(*) FROM cal_events GROUP BY cal_id') }
           .sum { |cal_id, events| registry.shown?(cal_id) ? events : 0 }
      end
    end

    # The calendars that no search sees, for a check of the user's setup; it runs no search:
    #
    #   cal.unsearched_calendars.map { |c| [c.name, c.reason] }
    #   # => [["Family", :not_stored], ["Work", :switched_off]]
    #
    # One that the user switched off isn't listed, as they know that Thunderbird doesn't
    # show its events.
    #
    # @return [Array<Unsearched>] two of the same name and reason are listed once.
    # @raise [Busy] as {#event_count}.
    # @raise [ProfileError] as {#event_count}.
    # @raise [UnsupportedSchema]
    # @raise [UnreadableDatabase]
    def unsearched_calendars
      with_fresh_dbs { |dbs| CalendarRegistry.read(@profile).unsearched(stored(dbs)) }
    end

    # @return [Integer, nil] the version of the stores' schema, 23 in
    #   Thunderbird 162; +nil+ without a store.
    # @raise [Busy] as {#event_count}.
    # @raise [UnsupportedSchema]
    # @raise [UnreadableDatabase]
    def schema_version
      with_fresh_dbs do |dbs|
        dbs.filter_map { |db| db.get_first_value('SELECT version FROM cal_calendar_schema_version') }.max
      end
    end

    # Search events by title / description / location.
    #
    #   cal.search(query: 'hang around', recurring: false, limit: 15).hits
    #   # the one-off events titled "…hang around" — not the 50 whose
    #   # description merely contains the common word "around"
    #
    # **Phrase-first, OR-fallback** ranking: when the query's words appear
    # *adjacently* in some event ({#search_db}'s +:phrase+), only those hits
    # are kept; the loose OR-any-word recall runs only as a fallback when no
    # event matches the phrase (so a scattered-word query like "vaadin party"
    # still hits). Within the kept set, most-words-matched ranks first,
    # newest breaks ties. A single-word query has no adjacency to enforce, so
    # it stays pure substring recall.
    #
    # A recurring series is stored as a master row dated at its first
    # occurrence, plus one row per modified occurrence. With a date range,
    # {Recurrence} expands it and each occurrence that overlaps the range is a hit
    # of its own, earliest first from an +after+:
    #
    #   cal.search(after: monday, before: friday_night, limit: 15).hits
    #   # => standup Mon, standup Wed, planning Thu, standup Fri
    #
    # Without one, the series surfaces once, dated at its current occurrence
    # (see {#current_of}), newest first. Google additionally splits a
    # "this-and-following" edit into separate masters
    # +UID_R<ical-datetime>@google.com+; {#base_uid} plus {#fold_series}
    # collapse the whole lot to that one hit.
    #
    # @param query [String] substring over title + DESCRIPTION + LOCATION;
    #   without one, every event the filters leave.
    # @param limit [Integer] max events.
    # @param after [Time, nil] only events that end after this instant, or start at
    #   it. So those already under way are found, such as a vacation begun last week.
    # @param before [Time, nil] only events starting on/before this instant.
    #   With only one of the two, a series is listed for two years from it, as
    #   most have no end ({Recurrence::MAX_SPAN}).
    # @param recurring [Boolean, nil] +true+ → only recurring events, +false+
    #   → only single (non-recurring) events, +nil+ → both.
    # @param now [Time] the clock {#current_of} reads.
    # @return [Page]
    # @raise [Busy] as {#event_count}.
    # @raise [ProfileError] as {#event_count}.
    # @raise [UnsupportedSchema]
    def search(limit:, query: '', after: nil, before: nil, recurring: nil, now: Time.now)
      words = query.to_s.scan(/[[:alnum:]]+/).map { |w| fold(w) }
      ranged = !(after || before).nil?
      today = local_midnight(now)
      # Only the fetch is guarded — the folding and ranking below run on
      # materialized rows and touch no connection.
      registry = nil
      rows, unsearched_calendars = with_fresh_dbs do |dbs|
        # After the copies, so that a calendar added meanwhile isn't taken for a removed one.
        registry = CalendarRegistry.read(@profile)
        # One more than asked for, or a long series would hide that there is more.
        [dbs.flat_map { |db| search_db(db, registry, words:, after:, before:, today:, limit: limit + 1) },
         registry.unsearched(stored(dbs))]
      end
      series =
        if ranged
          rows.map { |h| h.merge(recurring: h[:recurring] || h[:occurrence]).except(:occurrence) }
        else
          # Group on the *base* UID (see #base_uid), not the raw one, so Google's
          # this-and-following splits fold into one series instead of 20+ hits.
          rows.group_by { |h| [h[:cal_id], base_uid(h[:uid])] }.map { |_uid, group| fold_series(group, today) }
        end
      # Phrase-first: once any event matches the words adjacently, drop the
      # OR-any-word matches — else a two-word query floods with events sharing
      # only a common word (e.g. "around") in a description. The OR set is the
      # fallback when no event matches the phrase.
      series.select! { |h| h[:phrase] } if series.any? { |h| h[:phrase] }
      # Recurrence filter runs *after* folding: an occurrence row lacks the
      # master's HAS_RECURRENCE flag, so filtering per-row in SQL mislabeled
      # every occurrence "single" and leaked the whole series under
      # recurrence:single. Folding classifies the series as a whole first.
      series.select! { |h| h[:recurring] == recurring } unless recurring.nil?
      # Rank across stores by matched-word count, then date. :score/:phrase
      # are internal ranking keys (see #search_db), dropped from the shape.
      # From an +after+ the cap must cut the far end, not the days nearest it.
      order = after ? 1 : -1
      best = series.sort_by { |h| [-h[:score], order * h[:start].to_i] }.first(limit)
      hits = best.map { |h| Hit.new(**h.except(:score, :phrase, :cal_id, :uid), calendar: registry.name(h[:cal_id])) }
      Page.new(hits:, more: series.size > limit, unsearched_calendars:)
    end

    # Full event detail for one event; of a series, for the occurrence the id
    # names, edits included, also when it was moved since. The guest list is always
    # the series'.
    #
    # @param event_id [String] a {Hit}'s +id+. One that names a series but no
    #   occurrence, as {Testing::FakeProfile#event} returns, gives the current one
    #   (see {#current_of}).
    # @param now [Time] the clock {#current_of} reads.
    # @return [Event, nil] +nil+ if not found, also for an occurrence deleted since,
    #   or a calendar switched off or removed since.
    # @raise [Busy] as {#event_count}.
    # @raise [ProfileError] as {#event_count}.
    # @raise [UnsupportedSchema]
    def read(event_id, now: Time.now)
      cal_id, original, uid = ID.match(event_id)&.captures
      return unless uid

      with_fresh_dbs do |dbs|
        dbs.each do |db|
          # A recurring UID has several rows (master + occurrence exceptions);
          # prefer the master (recurrence_id NULL sorts first) for a stable read.
          rows = db.execute(<<~SQL, [cal_id, uid])
            SELECT id, title, event_start, event_end, event_start_tz, event_end_tz, flags, recurrence_id, cal_id, ical_status
            FROM cal_events WHERE cal_id = ? AND id = ?
            ORDER BY (recurrence_id IS NOT NULL)
          SQL
          next if rows.empty?

          registry = CalendarRegistry.read(@profile)
          break unless registry.shown?(cal_id)

          event, *edited = rows.map { |r| build_event(r).merge(row: r) }
          if original
            event = occurrence_at(Time.at(original.to_i).utc, [event, *edited], series_data(db, [cal_id, uid]))
            next unless event
          elsif event[:recurring]
            today = local_midnight(now)
            master = current_of(event, cal_id, series_data(db, [cal_id, uid]), today)
            event = pick_current([master, *edited], today).merge(recurring: true)
          end
          recurrence_id, _, status = event[:row].last(3)
          return Event.new(**event.except(:row, :gone, :cal_id, :uid), **properties(db, cal_id, uid, recurrence_id),
                           status:, attendees: attendees(db, cal_id, uid),
                           calendar: registry.name(cal_id))
        end
      end
      nil
    end

    # Idempotent, and safe while another thread shares this instance — the
    # next query reopens.
    #
    # @return [void]
    def close
      @lock.synchronize do
        @conns.each_value(&:close)
        @conns.clear
      end
    end

    # {#close}, then delete the copies on disk, for when the program exits.
    #
    # @return [void]
    def delete_snapshot
      close
      @lock.synchronize { @snapshots.each_value(&:delete) }
    end

    private

    # @yieldparam dbs [Array<SQLite3::Database>] a current copy of each store.
    # @yieldreturn [Object]
    # @return [Object] the block's value.
    # @raise [UnsupportedSchema]
    # @raise [UnreadableDatabase]
    def with_fresh_dbs
      @lock.synchronize do
        ensure_fresh
        yield @conns.values
      end
    rescue SQLite3::SQLException => e
      raise UnsupportedSchema.new('calendar', e.message)
    rescue SQLite3::Exception, SystemCallError, DatabaseSnapshot::CopyFailed => e
      raise UnreadableDatabase.new('calendar', e)
    end

    # (Re)snapshot + reopen each store whose source generation moved. While
    # Thunderbird is busy writing, the older copy keeps serving.
    #
    # @return [void]
    # @raise [Busy] when Thunderbird is busy and a store has no copy yet.
    def ensure_fresh
      @snapshots.each do |src, snap|
        next if @conns[src] ? snap.current? : !File.file?(src)
        next unless snap.refresh || @conns[src].nil?

        @conns.delete(src)&.close
        @conns[src] = SQLite3::Database.new(snap.path, flags: SQLite3::Constants::Open::READONLY)
      end
    end

    # @param dbs [Array<SQLite3::Database>]
    # @return [Array<String>] the ids of the calendars with events in a store.
    def stored(dbs) = dbs.flat_map { |db| db.execute('SELECT DISTINCT cal_id FROM cal_events').flatten }

    # Casefold + strip diacritics (NFD-decompose, drop the combining marks),
    # so a folded needle substring-matches a folded haystack accent-blind.
    #
    #   fold("Dröp")   # => "drop"
    #
    # @param str [String, nil]
    # @return [String] the folded text ("" for +nil+/blank).
    def fold(str) = str.to_s.unicode_normalize(:nfd).gsub(/\p{Mn}/, '').downcase

    # Fetch the date-filtered events (native SQL), then fold + match + score
    # in Ruby — never in SQL (the recurrence filter also runs in Ruby, after
    # {#fold_series}, since it's a per-*series* not per-row decision). Folding is a Ruby-side
    # +unicode_normalize+; as a per-row SQLite callback inside a correlated
    # subquery it pegged a core for tens of seconds, so the two SQL reads
    # here (events + their LOCATION/DESCRIPTION) are flat single scans and
    # all the folding runs once per field in-process.
    #
    # Matching is recall-first, mirroring the mail path (which ORs words +
    # bm25-ranks): a word matches if the folded query term is a substring of
    # the folded title/description/location, and a hit's +:score+ is how many
    # of the words matched — the calendar analogue of bm25 (no corpus stats
    # to rank with). Each hit also carries +:phrase+ ({#phrase_match?}), which
    # {#search} uses to prefer adjacent-word matches; the OR score is the
    # fallback ranking, never a stricter AND gate here: after
    # forgiving mail search, a bare AND's "fewer hits" would read as "no such
    # event exists".
    #
    # @param db [SQLite3::Database]
    # @param registry [CalendarRegistry]
    # @param words [Array<String>] pre-folded query terms (empty ⇒ list all).
    # @param after [Time, nil]
    # @param before [Time, nil]
    # @param today [Time] local midnight, for {#current_of}.
    # @param limit [Integer] see {#occurrences}.
    # @return [Array<Hash>] hits carrying +:score+/+:phrase+ (for {#search})
    #   and +:occurrence+ (for {#fold_series}); all dropped from the shape.
    def search_db(db, registry, words:, after:, before:, today:, limit:)
      filters = []
      binds = []
      # An end is exclusive, so it has to be past +after+; a start may be on it.
      # A whole day is one also without an end, as in #build_event.
      shortest = "CASE WHEN flags & #{ALL_DAY_FLAG} != 0 THEN #{DAY * 1_000_000} ELSE 1 END"
      { "max(event_start + #{shortest}, coalesce(event_end, event_start)) >" => after,
        'event_start <=' => before }.each do |compared, bound|
        next unless bound

        filters << "#{compared} CASE WHEN flags & #{ALL_DAY_FLAG} != 0 THEN ? ELSE ? END"
        binds.push(to_prtime(floating(bound)), to_prtime(bound))
      end
      where = filters.empty? ? '1' : filters.join(' AND ')
      # A master is dated at its first occurrence, so the range can't
      # select it; #occurrences decides once it is expanded.
      where = "(#{where}) OR (recurrence_id IS NULL AND flags & #{RECURRENCE_FLAG} != 0)" if after || before

      events = db.execute(<<~SQL, binds).select { |row| registry.shown?(row[8]) }
        SELECT id, title, event_start, event_end, event_start_tz, event_end_tz, flags, recurrence_id, cal_id
        FROM cal_events WHERE #{where}
      SQL
      text = searchable_text(db)
      series = nil

      events.flat_map do |row|
        loc, desc = text[[row[8], row[0], row[7]]]
        # recurrence_id is set only on a recurring series' occurrence rows
        # (NULL on a master or a single event); it's what marks the flood
        # rows so #fold_series can class the series recurring even though the
        # occurrence itself lacks the master's HAS_RECURRENCE flag.
        hit = build_event(row).merge(location: loc, occurrence: !row[7].nil? && row[7].to_i != 0)
        # Empty query → list everything (score 0, date-ordered by #search).
        if words.empty?
          hit = hit.merge(score: 0, phrase: false)
        else
          haystack = fold("#{row[1]} #{loc} #{desc}")
          score = words.count { |w| haystack.include?(w) }
          next [] if score.zero?

          hit = hit.merge(score: score, phrase: phrase_match?(haystack, words))
        end
        next [hit] unless hit[:recurring] && !hit[:occurrence]

        series ||= series_data(db)
        if after || before
          occurrences(hit, row[8], series, after:, before:, limit:)
        else
          [current_of(hit, row[8], series, today)]
        end
      end
    end

    # A master's hit repeated once per occurrence that overlaps the range, each
    # with its own start and end. A series {Recurrence} won't expand keeps its
    # one stored row, as long as that overlaps it.
    #
    # @param hit [Hash] the master's hit (see {#search_db}).
    # @param cal_id [String]
    # @param series [Array(Hash, Hash)] from {#series_data}.
    # @param after [Time, nil]
    # @param before [Time, nil]
    # @param limit [Integer] how many hits {#search} needs, so with an +after+,
    #   where the earliest come first, no more are needed of one series.
    # @return [Array<Hash>]
    def occurrences(hit, cal_id, series, after:, before:, limit:)
      return [] unless hit[:start]

      after = frame(hit, after)
      before = frame(hit, before)
      rec = recurrence(hit, cal_id, series)
      limit = nil unless after
      rec.starts(after:, before: before || (after + Recurrence::MAX_SPAN), limit:, lasting: lasting(hit))
         .map { |start| starting_at(hit, start, rec) }
    rescue Recurrence::Unexpandable => e
      log_unexpandable(cal_id, e)
      stored = at_stored_date(hit, cal_id, series)
      overlaps = (after.nil? || hit[:start] >= after || hit[:start] + lasting(hit) > after) &&
                 (before.nil? || hit[:start] <= before)
      overlaps && !stored[:gone] ? [stored] : []
    end

    # A series' event at the occurrence that would start at +original+ if it weren't
    # edited.
    #
    # @param original [Time]
    # @param events [Array<Hash>] every row of one UID, with its +:row+ (see {#read}).
    # @param series [Array(Hash, Hash)] from {#series_data}.
    # @return [Hash, nil] +nil+ when the series no longer has it.
    def occurrence_at(original, events, series)
      masters, edited = events.partition { |event| event[:row][7].nil? }
      found = edited.find { |event| to_time(event[:row][7]) == original }
      return found.merge(recurring: true) if found

      master = masters.first
      return unless master && master[:start]

      begin
        rec = recurrence(master, master[:cal_id], series)
        start = rec.starts(after: original, before: original).first
        start && starting_at(master, start, rec)
      rescue Recurrence::Unexpandable => e
        log_unexpandable(master[:cal_id], e)
        at_stored_date(master, master[:cal_id], series) if master[:start] == original
      end
    end

    # @param hit [Hash] the hit of a master that {Recurrence} won't expand.
    # @param cal_id [String]
    # @param series [Array(Hash, Hash)] from {#series_data}.
    # @return [Hash] it at its one stored date; marked +gone+ when that date was
    #   edited, as then it has a row of its own.
    def at_stored_date(hit, cal_id, series)
      edited = series.last[[cal_id, hit[:uid]]]&.include?(hit[:start].to_i)
      edited ? hit.merge(gone: true) : hit.merge(id: id_of(cal_id, hit[:uid], hit[:start]))
    end

    # A master's hit dated at the series' current occurrence: the first on
    # or after +today+, else the last before it, so an ended series shows
    # when it last met.
    #
    #   current_of(standup, 'c1', series, Time.local(2026, 11, 17))
    #   # => standup's hit with start: 2026-11-18 07:00 UTC — Wednesday's
    #
    # It keeps its stored first date when nothing falls within
    # {Recurrence::MAX_SPAN} either side, or the series won't expand. When that
    # date was edited or deleted as well, it is marked +gone+ ({#pick_current}).
    #
    # @param hit [Hash] the master's hit (see {#search_db}).
    # @param cal_id [String]
    # @param series [Array(Hash, Hash)] from {#series_data}.
    # @param today [Time] local midnight.
    # @return [Hash]
    def current_of(hit, cal_id, series, today)
      return hit unless hit[:start]

      today = frame(hit, today)
      rec = recurrence(hit, cal_id, series)
      start = rec.starts(after: today, before: nil).first || rec.starts(after: nil, before: today - 1).last
      start ||= rec.starts(after: hit[:start], before: hit[:start]).first
      start ? starting_at(hit, start, rec) : hit.merge(gone: true)
    rescue Recurrence::Unexpandable => e
      log_unexpandable(cal_id, e)
      at_stored_date(hit, cal_id, series)
    end

    # @param hits [Array<Hash>] dated hits of one series.
    # @param today [Time] local midnight.
    # @return [Hash] the earliest on or after +today+, else the latest; one
    #   marked +gone+, whose date no longer takes place, only if all are.
    def pick_current(hits, today)
      hits = hits.reject { |h| h[:gone] }.then { |live| live.empty? ? hits : live }
      upcoming = hits.select { |h| h[:start] && h[:start] >= frame(h, today) }
      upcoming.empty? ? hits.max_by { |h| h[:start].to_i } : upcoming.min_by { |h| h[:start] }
    end

    # Names the calendar, not the event: the organizer's program wrote the UID.
    #
    # @param cal_id [String]
    # @param error [Recurrence::Unexpandable]
    # @return [void]
    def log_unexpandable(cal_id, error)
      ThunderbirdDesktop.logger.warn("not expanding a recurring event in calendar #{cal_id}: #{error.message}")
    end

    # @param hit [Hash] a master's (see {#search_db}).
    # @param cal_id [String]
    # @param series [Array(Hash, Hash)] from {#series_data}.
    # @return [Recurrence] the series of a master's hit.
    # @raise [Recurrence::Unexpandable]
    def recurrence(hit, cal_id, series)
      lines, overridden = series.map { |by_key| by_key.fetch([cal_id, hit[:uid]], nil) }
      Recurrence.new(start: hit[:start], tz: hit[:start_tz], lines: lines || [], overridden: overridden || Set.new)
    end

    # @param hit [Hash] a master's.
    # @param start [Time]
    # @param rec [Recurrence] its series.
    # @return [Hash] its occurrence at +start+: with that one's id and end.
    def starting_at(hit, start, rec)
      finish = rec.finish(start, lasting(hit)) if hit[:finish]
      hit.merge(id: id_of(hit[:cal_id], hit[:uid], start), start:, finish:)
    end

    # @param hit [Hash] a dated hit.
    # @return [Numeric] seconds; 0 without an end.
    def lasting(hit) = hit[:finish] ? hit[:finish] - hit[:start] : 0

    # @param cal_id [String]
    # @param uid [String]
    # @param original [Time, nil] when an occurrence starts unless edited, so that
    #   its id stays the same when it is; +nil+ for a single event, or a whole series.
    # @return [String] {Hit#id}, which {ID} reads.
    def id_of(cal_id, uid, original = nil) = "#{cal_id}#{"@#{original.to_i}" if original}/#{uid}"

    # +time+'s local wall clock labelled UTC, the frame an all-day event is
    # stored in:
    #
    #   floating(Time.local(2026, 6, 1))   # => 2026-06-01 00:00:00 UTC, in any zone
    #
    # @param time [Time] a machine-local instant: a bound, or today's midnight.
    # @return [Time]
    def floating(time)
      local = time.getlocal
      Time.utc(local.year, local.month, local.day, local.hour, local.min, local.sec)
    end

    # @param hit [Hash] a dated hit.
    # @param time [Time, nil]
    # @return [Time, nil] +time+ to compare +hit+'s start with: {#floating}
    #   for an all-day hit, else unchanged.
    def frame(hit, time) = hit[:all_day] && time ? floating(time) : time

    # @param now [Time]
    # @return [Time] the start of +now+'s day, machine-local.
    def local_midnight(now)
      local = now.getlocal
      Time.local(local.year, local.month, local.day)
    end

    # One flat scan each of the recurrence lines and of the edited
    # occurrences' original starts, keyed by +[cal_id, uid]+ — a UID alone
    # can repeat across calendars.
    #
    # @param db [SQLite3::Database]
    # @param only [Array(String, String), nil] one +[cal_id, uid]+ to read
    #   instead of all.
    # @return [Array(Hash{Array(String, String) => Array<String>}, Hash{Array(String, String) => Set<Integer>})]
    #   the +icalString+ lines, and the +recurrence_id+s in epoch seconds.
    def series_data(db, only = nil)
      binds = only || []
      lines = {}
      db.execute("SELECT cal_id, item_id, icalString FROM cal_recurrence#{' WHERE cal_id = ? AND item_id = ?' if only}",
                 binds) do |cal_id, uid, ical|
        (lines[[cal_id, uid]] ||= []) << ical
      end
      overridden = {}
      db.execute('SELECT cal_id, id, recurrence_id FROM cal_events ' \
                 "WHERE recurrence_id IS NOT NULL#{' AND cal_id = ? AND id = ?' if only}", binds) do |cal_id, uid, rid|
        (overridden[[cal_id, uid]] ||= Set.new) << (rid / 1_000_000)
      end
      [lines, overridden]
    end

    # Whether the query's words appear *adjacently* in +folded_haystack+
    # (token-separated by any non-alnum run). Collapsing punctuation to single
    # spaces makes the joined needle a plain substring test:
    #
    #   phrase_match?("hammer drop hang around", %w[hang around])  # => true
    #   phrase_match?("hangaround event",        %w[hang around])  # => false
    #   phrase_match?("hangout notes",           %w[hang])         # => true  (single word ⇒ substring)
    #
    # A single-word needle has no interior space, so it degrades to today's
    # substring recall — the phrase gate only bites multi-word queries.
    #
    # @param folded_haystack [String] already {#fold}ed title+location+desc.
    # @param words [Array<String>] pre-folded query terms.
    # @return [Boolean]
    def phrase_match?(folded_haystack, words)
      folded_haystack.gsub(/[^[:alnum:]]+/, ' ').include?(words.join(' '))
    end

    # The recurring-series UID shared by Google's this-and-following splits:
    # strip the +_R<ical-datetime>+ suffix Thunderbird stores on each split
    # master, so they fold into one series (see {#search}).
    #
    #   base_uid("6soj…_R20191024T103000@google.com")  # => "6soj…@google.com"
    #   base_uid("0k6drt…@google.com")                 # => "0k6drt…@google.com" (unchanged)
    #
    # @param id [String] a +cal_events.id+.
    # @return [String] the id with any split suffix removed.
    def base_uid(id) = id.to_s.sub(/_R\d{8}T\d{6}(?=@|\z)/, '')

    # Collapse the stored rows of one series — a single event is one row; a
    # recurring series is a master plus one row per modified occurrence, plus
    # (for Google) one master per this-and-following split — into a single
    # hit, so a weekly meeting surfaces once instead of once per occurrence or
    # split. The series counts as recurring if any row is a master
    # (HAS_RECURRENCE) or an occurrence (recurrence_id set), a phrase hit if
    # any row matched the phrase; the current row represents it (see
    # {#pick_current}; its real id stays the read handle), and the group's
    # best word-count is its score.
    #
    # @param group [Array<Hash>] rows sharing a {#base_uid} (from {#search_db}),
    #   masters already at their {#current_of} dates.
    # @param today [Time] local midnight.
    # @return [Hash] one merged hit (search shape + +:score+ + +:phrase+).
    def fold_series(group, today)
      recurring = group.any? { |h| h[:recurring] || h[:occurrence] }
      rep = pick_current(group, today)
      rep.merge(recurring: recurring, score: group.map { |h| h[:score] }.max,
                phrase: group.any? { |h| h[:phrase] }).except(:occurrence, :gone)
    end

    # One flat scan of the LOCATION/DESCRIPTION properties (vs. a correlated
    # subquery per event), indexed by event row for the Ruby-side match.
    #
    # @param db [SQLite3::Database]
    # @return [Hash{Array(String, String, Integer) => Array(String, String)}]
    #   +[cal_id, id, recurrence_id] => [location, description]+.
    def searchable_text(db)
      by_row = Hash.new { |h, k| h[k] = [nil, nil] }
      db.execute(<<~SQL) do |cal_id, item_id, recurrence_id, key, value|
        SELECT cal_id, item_id, recurrence_id, key, value FROM cal_properties WHERE key IN ('LOCATION','DESCRIPTION')
      SQL
        by_row[[cal_id, item_id, recurrence_id]][key == 'LOCATION' ? 0 : 1] = value
      end
      by_row
    end

    # @param row [Array] +[id, title, start_us, end_us, start_tz, end_tz, flags,
    #   recurrence_id, cal_id]+
    # @return [Hash{Symbol => Object}] {Hit}'s fields but the location and the
    #   calendar's name, with the +:cal_id+ and +:uid+ its id is made of. A hash, as
    #   the ranking hangs keys of its own on it.
    def build_event(row)
      uid, title, start_us, end_us, start_tz, finish_tz, flags, recurrence_id, cal_id = row
      start = to_time(start_us)
      finish = to_time(end_us)
      all_day = (flags.to_i & ALL_DAY_FLAG) != 0
      # Some programs write a one-day event's end as its start, and Thunderbird stores that.
      finish = [finish, start + DAY].compact.max if all_day && start
      {
        id: id_of(cal_id, uid, to_time(recurrence_id)), cal_id:, uid:, title:,
        start:, finish:, start_tz:, finish_tz:, all_day:,
        recurring: (flags.to_i & RECURRENCE_FLAG) != 0
      }
    end

    # The event's attendees + organizer, over the raw +ATTENDEE+/+ORGANIZER+
    # lines in +cal_attendees+ (the one field Thunderbird leaves as opaque
    # ICS — {IcalLine.attendee} does the parsing). Master row only
    # (recurrence_id NULL) — the canonical guest list, not per-occurrence RSVP
    # overrides. Organizer(s) sort first, attendees keep file order.
    #
    # @param db [SQLite3::Database]
    # @param cal_id [String]
    # @param event_id [String]
    # @return [Array<IcalLine::Attendee>] +[]+ for an event with no guests.
    def attendees(db, cal_id, event_id)
      rows = db.execute('SELECT icalString FROM cal_attendees ' \
                        'WHERE cal_id = ? AND item_id = ? AND recurrence_id IS NULL', [cal_id, event_id])
      people = rows.filter_map { |(ical)| IcalLine.attendee(ical) unless ical.to_s.strip.empty? }
      orgs, guests = people.partition(&:organizer?)
      orgs + guests
    end

    # @param db [SQLite3::Database]
    # @param cal_id [String]
    # @param event_id [String]
    # @param recurrence_id [Integer, nil] the row's own; +nil+ for a master or
    #   a single event.
    # @return [Hash] +{location:, description:}+ of one +cal_events+ row.
    def properties(db, cal_id, event_id, recurrence_id)
      props = db.execute('SELECT key, value FROM cal_properties ' \
                         'WHERE cal_id = ? AND item_id = ? AND recurrence_id IS ?',
                         [cal_id, event_id, recurrence_id]).to_h
      { location: props['LOCATION'], description: props['DESCRIPTION'] }
    end

    # @param prtime_us [Integer, nil] PRTime microseconds since epoch.
    # @return [Time, nil] 0 is a date too, that of a birthday on 1970-01-01.
    def to_time(prtime_us) = prtime_us && Time.at(prtime_us / 1_000_000).utc

    # @param time [Time]
    # @return [Integer]
    def to_prtime(time) = (time.to_i * 1_000_000)
  end
end
