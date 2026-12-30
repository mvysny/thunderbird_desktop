# frozen_string_literal: true

require 'open3'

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
  # A Flatpak isn't on the +PATH+: a profile of one is opened with
  # +flatpak run org.mozilla.thunderbird+, or whichever {Profile#flatpak_id} says.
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

    # @param profile [Profile, nil] of the Thunderbird to start. The draft opens in
    #   it if it was picked with +profile_dir:+; any other is the one Thunderbird
    #   opens by itself.
    # @param thunderbird_bin [String, nil] test seam — the executable, a PATH name
    #   or an absolute path; +nil+ takes the profile's.
    # @param spawn [#call, nil] test seam — a callable given the argument that
    #   returns a +Process::Status+; +nil+ starts it for real.
    # @return [Launcher]
    def initialize(profile: nil, thunderbird_bin: nil, spawn: nil)
      @flatpak_id = profile&.flatpak_id unless thunderbird_bin
      @bin = thunderbird_bin || (@flatpak_id ? 'flatpak' : 'thunderbird')
      @options = profile&.variant == :override ? ['-profile', seen_dir(profile)] : []
      @spawn = spawn
    end

    # Returns once Thunderbird is started, not when its window is open.
    #
    # @param arg [String] a +mailto:+ URI or a filesystem path.
    # @return [void]
    # @raise [Error] if the binary or the Flatpak is missing or can't be started.
    def launch(arg)
      bin = resolve(@bin) or
        raise Error, "Thunderbird executable #{@bin.inspect} not found on PATH — " \
                     'is Thunderbird installed?'
      # Asked first, as +setsid+ succeeds whatever becomes of +flatpak run+.
      if @flatpak_id && !flatpak_installed?(bin)
        raise Error, "Thunderbird's Flatpak #{@flatpak_id} isn't installed. If another Thunderbird has replaced " \
                     'it, start that one once, so that it takes over the profile, and try again.'
      end

      status = @spawn ? @spawn.call(arg) : detached_spawn(bin, arg)
      raise Error, "couldn't start Thunderbird (exit status #{status.exitstatus.inspect})." unless status.success?
    rescue SystemCallError => e
      raise Error, "couldn't start Thunderbird (#{e.message})."
    end

    private

    # The sandbox shows the Flatpak's +.thunderbird+ in the home as well, and a
    # Thunderbird running on it is only reached by that path: by the real one
    # nothing opens, and nothing says so.
    #
    # @param profile [Profile]
    # @return [String] its folder, as its Thunderbird names it.
    def seen_dir(profile)
      @flatpak_id ? profile.dir.sub("/.var/app/#{@flatpak_id}/.thunderbird/", '/.thunderbird/') : profile.dir
    end

    # @param bin [String] the executable's path.
    # @param arg [String] the argument to open.
    # @return [Process::Status] of +setsid+, which exits at once.
    def detached_spawn(bin, arg)
      run = @flatpak_id ? ['run', @flatpak_id] : []
      command = ['setsid', '--fork', bin, *run, *@options, arg]
      pid = Process.spawn(environment, *command, unsetenv_others: true, in: File::NULL, out: File::NULL,
                                                 err: File::NULL, chdir: Dir.home)
      Process.wait2(pid).last
    end

    # @param flatpak [String] its path.
    # @return [Boolean]
    def flatpak_installed?(flatpak)
      Open3.capture2e(environment, flatpak, 'info', @flatpak_id, unsetenv_others: true).last.success?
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
    # @return [String, nil] the path of the executable; +nil+ when there is none.
    def resolve(bin)
      return (bin if File.executable?(bin)) if bin.include?(File::SEPARATOR)

      ENV.fetch('PATH', '').split(File::PATH_SEPARATOR).map { |dir| File.expand_path(bin, dir) }
         .find { |path| File.executable?(path) }
    end
  end
end
