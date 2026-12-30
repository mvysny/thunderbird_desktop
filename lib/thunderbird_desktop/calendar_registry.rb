# frozen_string_literal: true

module ThunderbirdDesktop
  # The calendars the user has in Thunderbird, by +prefs.js+: what each is called,
  # and whether Thunderbird shows its events and has them on disk.
  #
  #   registry = CalendarRegistry.read(profile)
  #   registry.shown?('5e0c1bd0-…')        # => true, unless switched off or removed
  #   registry.name('5e0c1bd0-…')          # => "Work"
  #   registry.unsearched(['5e0c1bd0-…'])  # => ["Family"], a CalDAV one without Offline Support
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
    def self.read(profile)
      calendars = Hash.new { |h, id| h[id] = {} }
      if File.file?(profile.prefs_path)
        File.foreach(profile.prefs_path, encoding: 'UTF-8') do |line|
          m = line.scrub.match(PREF) or next
          calendars[m[1]][m[2]] = Accounts.pref_value(m[3])
        end
      end
      new(calendars: calendars.to_h)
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

    # The calendars whose events Thunderbird keeps in memory only, so that no search
    # sees them. One the user switched off is left out, as Thunderbird doesn't show
    # its events either; so is one without a type or an address, left of a calendar
    # that is gone, which Thunderbird deletes at its next start.
    #
    # @param stored [Array<String>] the ids of those with events in a store. They
    #   are searched whatever +prefs.js+ says: an add-on's calendar can be one that
    #   is always cached, which only the add-on's code tells.
    # @return [Array<String>] their names.
    def unsearched(stored)
      @calendars.except(*stored).reject { |_, prefs| leftover?(prefs) || on_disk?(prefs) || switched_off?(prefs) }
                .map { |id, _| name(id) }.uniq
    end

    private

    # @param prefs [Hash{String => Object}]
    # @return [Boolean]
    def leftover?(prefs) = prefs.values_at('type', 'uri').any? { |value| value.to_s.empty? }

    # @param prefs [Hash{String => Object}]
    # @return [Boolean]
    def on_disk?(prefs) = prefs['type'] == 'storage' || prefs['cache.enabled'] == true

    # @param prefs [Hash{String => Object}]
    # @return [Boolean]
    def switched_off?(prefs)
      # Thunderbird writes the string when it does so itself, after a failure.
      [true, 'true'].include?(prefs['disabled'])
    end
  end
end
