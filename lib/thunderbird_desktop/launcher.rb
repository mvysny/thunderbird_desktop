# frozen_string_literal: true

module ThunderbirdDesktop
  # Opens a draft in the user's Thunderbird: in the running one, or by starting
  # it. The argument is one Thunderbird understands on its command line:
  #
  #   Launcher.new.launch('mailto:a@x.com?body=hi')              # compose window
  #   Launcher.new.launch('/…/my-app-outbox/handoff-3f9c….eml')  # a draft, in a compose window
  #   Launcher.new.launch('/…/my-app-outbox/handoff-8a1d….ics')  # import wizard
  #
  # {MailtoUri} builds the first, {ReplyDraft} and {IcsEvent} the files, which
  # {Outbox} puts where Thunderbird can read them. Nothing is sent or imported:
  # the argument only *opens* a window, which the user reviews and commits.
  #
  # Thunderbird opens its default profile, so one the caller picked is named to it
  # (+-profile+), which also reaches a Thunderbird already running on it, and starts
  # one beside any that runs on another.
  #
  # == Why detached (+setsid --fork+)
  #
  # A Thunderbird that wasn't running starts here as the user's own. It must
  # outlive this program, a Ctrl-C in its terminal included, and {#launch} must
  # not wait for it. So it gets its own session and none of our pipes: a
  # +capture+ of its output would block until the user quits Thunderbird. Nor
  # does it get our Bundler environment, which it would pass to everything it
  # starts.
  class Launcher
    # Thunderbird isn't there or can't be started.
    class Error < ThunderbirdDesktop::Error; end

    # @return [Regexp] the variables Bundler changes for its own program.
    BUNDLER_VARIABLES = /\A(?:BUNDLE|GEM_|RUBYOPT\z|RUBYLIB\z|RB_USER_INSTALL\z|MANPATH\z|PATH\z)/

    # @param profile [Profile, nil] the one to open the draft in, if it was picked
    #   with +profile_dir:+; any other is the one Thunderbird opens by itself.
    # @param thunderbird_bin [String] test seam — the executable, a PATH name
    #   (default +"thunderbird"+) or an absolute path.
    # @param spawn [#call, nil] test seam — a callable given the argument that
    #   returns a +Process::Status+; +nil+ starts it for real.
    # @return [Launcher]
    def initialize(profile: nil, thunderbird_bin: 'thunderbird', spawn: nil)
      @options = profile&.variant == :override ? ['-profile', profile.dir] : []
      @thunderbird_bin = thunderbird_bin
      @spawn = spawn || method(:detached_spawn)
    end

    # Returns once Thunderbird is started, not when its window is open.
    #
    # @param arg [String] a +mailto:+ URI or a filesystem path.
    # @return [void]
    # @raise [Error] if the binary is missing or can't be started.
    def launch(arg)
      unless resolvable?(@thunderbird_bin)
        raise Error, "Thunderbird executable #{@thunderbird_bin.inspect} not found on PATH — " \
                     'is Thunderbird installed?'
      end

      status = @spawn.call(arg)
      raise Error, "couldn't start Thunderbird (exit status #{status.exitstatus.inspect})." unless status.success?
    rescue SystemCallError => e
      raise Error, "couldn't start Thunderbird (#{e.message})."
    end

    private

    # @param arg [String] the argument to open.
    # @return [Process::Status] of +setsid+, which exits at once.
    def detached_spawn(arg)
      command = ['setsid', '--fork', @thunderbird_bin, *@options, arg]
      pid = Process.spawn(environment, *command, unsetenv_others: true, in: File::NULL, out: File::NULL,
                                                 err: File::NULL, chdir: Dir.home)
      Process.wait2(pid).last
    end

    # Ours, with what Bundler did to it undone. Not +Bundler.unbundled_env+ as it
    # is: that is the environment this program was started with, so a +HOME+ set
    # since would be lost, and Thunderbird would open another profile.
    #
    # @return [Hash{String => String}]
    def environment
      return ENV.to_h unless defined?(Bundler)

      ENV.to_h.reject { |name, _| name.match?(BUNDLER_VARIABLES) }
         .merge(Bundler.unbundled_env.select { |name, _| name.match?(BUNDLER_VARIABLES) })
    end

    # @param bin [String] a PATH name or absolute path.
    # @return [Boolean] whether it resolves to an executable.
    def resolvable?(bin)
      return File.executable?(bin) if bin.include?(File::SEPARATOR)

      ENV.fetch('PATH', '').split(File::PATH_SEPARATOR).any? do |dir|
        File.executable?(File.join(dir, bin))
      end
    end
  end
end
