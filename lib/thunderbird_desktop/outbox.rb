# frozen_string_literal: true

require 'fileutils'
require 'securerandom'

module ThunderbirdDesktop
  # A folder for the drafts {Launcher} opens, placed where Thunderbird can read
  # it:
  #
  #   outbox = Outbox.new(profile:, name: 'my-app-outbox')
  #   Launcher.new.launch(outbox.stage(ics, 'ics'))   # …/my-app-outbox/handoff-3f9c….ics
  #   outbox.close                                    # deletes what it staged
  #
  # The only class here that writes beside Thunderbird's data, so a program that
  # only reads never does: the folder appears with the first {#stage}.
  #
  # == Where it is
  #
  # A Thunderbird snap can't read a hidden folder of the home (+~/.cache+), and
  # doesn't say so: its import wizard reports "no events". So a snap's drafts go
  # in the snap's own folder, and any other's in the profile
  # (+design/thunderbird.md+ § "Platform confinement").
  #
  # == When to close
  #
  # When the program exits, not after the launch: Thunderbird reads the file
  # when its window opens, seconds later. A program that exits at once can
  # out-race a Thunderbird still starting.
  #
  # @api private
  class Outbox
    # A draft can't be written, as when the disk is full.
    #
    # @api public
    class Error < ThunderbirdDesktop::Error; end

    # @return [String] absolute path of the folder, there or not.
    attr_reader :dir

    # @param profile [Profile] of the Thunderbird that will open the drafts.
    # @param name [String] the folder's name, which should say whose it is.
    # @return [Outbox]
    def initialize(profile:, name:)
      base = profile.snap? ? File.dirname(Profile::SNAP_ROOT) : profile.dir
      @dir = File.join(base, name)
      @staged = []
      @lock = Mutex.new
    end

    # @param content [String] the file's bytes.
    # @param ext [String] its extension, which tells Thunderbird what it is.
    # @return [String] the staged file's absolute path.
    # @raise [Error]
    def stage(content, ext)
      FileUtils.mkdir_p(@dir, mode: 0o700)
      path = File.join(@dir, "handoff-#{SecureRandom.hex(8)}.#{ext}")
      @lock.synchronize { @staged << path }
      File.binwrite(path, content)
      path
    rescue SystemCallError => e
      raise Error, "couldn't write the draft (#{e.message})."
    end

    # Deletes the files this instance staged. Idempotent.
    #
    # @return [void]
    def close
      FileUtils.rm_f(@lock.synchronize { @staged.slice!(0..) })
    end
  end
end
