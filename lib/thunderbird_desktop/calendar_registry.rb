# frozen_string_literal: true

module ThunderbirdDesktop
  # The calendars the user has in Thunderbird, by +prefs.js+: what each is called,
  # and whether Thunderbird shows its events and has them on disk.
  #
  #   registry = CalendarRegistry.read(profile)
  #   registry.shown?('5e0c1bd0-…')        # => true, unless switched off or removed
  #   registry.name('5e0c1bd0-…')          # => "Work"
  #   registry.unsearched(['5e0c1bd0-…'])
  #   # => [#<data … name="Family", reason=:not_stored>], a CalDAV one without Offline Support
  #
  # A fresh read per call, so a calendar added while the program runs is seen.
  # Reads only the +calendar.registry.*+ lines.
  #
  # Immutable.
  #
  # @api private
  class CalendarRegistry
    # @return [Regexp] one +calendar.registry.<id>.<name>+ pref line.
    PREF = /\Auser_pref\("calendar\.registry\.([^."]+)\.([^"]+)",\s*(.*)\);\s*\z/

    # @param profile [Profile]
    # @return [CalendarRegistry]
    # @raise [ProfileError] without a +prefs.js+, as every calendar would then seem removed.
    def self.read(profile)
      calendars = Hash.new { |h, id| h[id] = {} }
      File.foreach(profile.prefs_path, encoding: 'UTF-8') do |line|
        m = line.scrub.match(PREF) or next
        calendars[m[1]][m[2]] = Accounts.pref_value(m[3])
      end
      new(calendars: calendars.to_h)
    rescue Errno::ENOENT
      raise ProfileError, "can't tell which calendars Thunderbird shows: #{profile.prefs_path} is missing."
    end

    # @param calendars [Hash{String => Hash{String => Object}}] a calendar's id → its prefs.
    # @return [CalendarRegistry]
    def initialize(calendars:)
      @calendars = calendars
    end

    # @param id [String] a store's +cal_id+.
    # @return [Boolean] whether Thunderbird shows its events: not of a calendar that
    #   was switched off or removed, whose rows can still be in the store.
    def shown?(id)
      prefs = @calendars[id]
      !prefs.nil? && !leftover?(prefs) && !switched_off?(prefs)
    end

    # @param id [String] a store's +cal_id+.
    # @return [String] the id itself for a calendar without a name.
    def name(id) = @calendars.dig(id, 'name') || id

    # The calendars that the user has but no search sees: Thunderbird keeps their
    # events in memory only, or switched them off by itself. One the user switched off
    # is left out, as they know that Thunderbird doesn't show its events; so is one
    # without a type or an address, left of a calendar that is gone, which Thunderbird
    # deletes at its next start.
    #
    # @param stored [Array<String>] the ids of those with events in a store. These are
    #   on disk whatever +prefs.js+ says: an add-on's calendar can be one that is
    #   always cached, which only the add-on's code tells.
    # @return [Array<Calendar::Unsearched>] one that is switched off and not on disk
    #   either is +:switched_off+.
    def unsearched(stored)
      unseen = @calendars.filter_map do |id, prefs|
        next if leftover?(prefs)

        reason = if switched_off?(prefs)
                   :switched_off if failed?(prefs)
                 elsif !on_disk?(prefs) && !stored.include?(id)
                   :not_stored
                 end
        Calendar::Unsearched.new(name: name(id), reason:) if reason
      end
      unseen.uniq
    end

    private

    # @param prefs [Hash{String => Object}]
    # @return [Boolean]
    def leftover?(prefs) = prefs.values_at('type', 'uri').any? { |value| value.to_s.empty? }

    # @param prefs [Hash{String => Object}]
    # @return [Boolean]
    def on_disk?(prefs) = prefs['type'] == 'storage' || prefs['cache.enabled'] == true

    # @param prefs [Hash{String => Object}]
    # @return [Boolean] by the user or by Thunderbird, see {#failed?}.
    def switched_off?(prefs) = on?(prefs['disabled'])

    # @param prefs [Hash{String => Object}] of a calendar that is switched off.
    # @return [Boolean] whether Thunderbird did that, not the user: a login failed, say,
    #   or the calendar's add-on is missing.
    def failed?(prefs)
      # Only Thunderbird writes the string. With an add-on missing it writes true, as for
      # the user, and tells by the other pref that it will switch the calendar on again.
      prefs['disabled'] == 'true' || on?(prefs['auto-enabled'])
    end

    # @param value [Object] a pref's.
    # @return [Boolean]
    def on?(value) = [true, 'true'].include?(value)
  end
end
