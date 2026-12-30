# frozen_string_literal: true

class Testbed
  # A headless Thunderbird that takes scripts:
  #
  #   session = Session.start(home: '/tmp/x', profile_dir: '/tmp/x/profile')
  #   session.execute('arguments[0](Services.appinfo.version)')  # => "162.0"
  #   session.stop
  #
  # It can't meet the developer's own profile: it gets the home and the profile
  # it is given, and talks to no other Thunderbird.
  class Session
    # @param home [String]
    # @param profile_dir [String]
    # @param options [Hash{Symbol => Object}] see {#initialize}.
    # @return [Session]
    # @raise [RuntimeError] when Thunderbird doesn't come up.
    def self.start(home:, profile_dir:, **options) = new(home:, profile_dir:, **options).tap(&:start)

    # @param home [String]
    # @param profile_dir [String]
    # @param command [Array<String>] what starts Thunderbird.
    # @param env [Hash{String => String}] what the command needs in its environment.
    def initialize(home:, profile_dir:, command: ['thunderbird'], env: {})
      @home = home
      @profile_dir = profile_dir
      @command = command
      @env = env
    end

    # @return [void]
    def start
      env = { 'HOME' => @home, 'XDG_CONFIG_HOME' => "#{@home}/.config", 'XDG_CACHE_HOME' => "#{@home}/.cache",
              'XDG_DATA_HOME' => "#{@home}/.local/share", 'MOZ_CRASHREPORTER_DISABLE' => '1',
              # Without it a script gets no more than a web page may.
              'MOZ_REMOTE_ALLOW_SYSTEM_ACCESS' => '1', **@env }
      # A process group of its own, so that #stop reaches its child processes.
      @pid = Process.spawn(env, *@command, '--headless', '--no-remote', '--marionette', '-profile', @profile_dir,
                           pgroup: true, in: File::NULL, out: log, err: %i[child out])
      @port = wait_for_port
      started = true
    ensure # not a rescue, which a SIGTERM's SignalException would pass
      stop unless started
    end

    # @param script [String] see {Marionette#execute}.
    # @param args [Array]
    # @param timeout [Numeric] seconds.
    # @return [Object]
    # @raise [Marionette::Error]
    def execute(script, args: [], timeout: 60)
      marionette = Marionette.connect(port: @port)
      marionette.execute(script, args:, timeout:)
    ensure
      marionette&.close
    end

    # Returns once all its processes are gone. It doesn't get to tidy up, and
    # nothing reads the profile afterwards.
    #
    # @return [void]
    def stop
      return unless @pid

      Process.kill('TERM', -@pid)
      200.times { running? ? sleep(0.05) : break }
      # Reaped only at the end: until then the group exists, and its number can't be reused.
      Process.kill('KILL', -@pid)
      sleep 0.05 while running?
      Process.wait(@pid)
    ensure
      @pid = nil
    end

    private

    # @return [String]
    def log = File.join(@home, 'thunderbird.log')

    # Whether any process of the group is, as a Flatpak's first one exits before
    # Thunderbird does. Zombies don't count: in a container nothing may reap them.
    #
    # @return [Boolean]
    def running?
      Dir.glob('/proc/[0-9]*/stat').any? do |file|
        # "42 (name, may have spaces) S <parent> <group> …"
        state, _parent, group = File.read(file).rpartition(')').last.split
        group.to_i == @pid && !%w[Z X].include?(state)
      rescue Errno::ENOENT, Errno::ESRCH
        false # It exited meanwhile.
      end
    end

    # @return [Boolean]
    def exited? = !Process.wait(@pid, Process::WNOHANG).nil?

    # @return [Integer] the port Thunderbird chose, which it writes to the profile.
    # @raise [RuntimeError] after 60 s, or when Thunderbird exits first.
    def wait_for_port
      file = File.join(@profile_dir, 'MarionetteActivePort')
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 60
      until File.size?(file)
        if exited?
          @pid = nil
          raise "Thunderbird exited:\n#{File.read(log)}"
        end
        if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
          raise "no Marionette after 60 s:\n#{File.read(log)}"
        end

        sleep 0.05
      end
      Integer(File.read(file).strip)
    end
  end
end
