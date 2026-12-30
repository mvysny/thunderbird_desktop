# frozen_string_literal: true

require 'tmpdir'

describe ThunderbirdDesktop::Launcher do
  Launcher = ThunderbirdDesktop::Launcher

  # Stands in for a Process::Status.
  Status = Struct.new(:exitstatus) do
    def success? = exitstatus.zero?
  end

  it 'spawns the resolvable binary with the argument' do
    seen = []
    Launcher.new(thunderbird_bin: '/bin/sh', # any resolvable executable
                 spawn: ->(arg) { Status.new(0).tap { seen << arg } }).launch('mailto:a@x.com')
    assert_equal ['mailto:a@x.com'], seen
  end

  it 'raises Error when the binary cannot be found (before spawning)' do
    spawned = false
    l = Launcher.new(thunderbird_bin: '/nonexistent/thunderbird-xyz', spawn: ->(_) { spawned = true })
    err = assert_raises(Launcher::Error) { l.launch('/tmp/x.ics') }
    assert_match(/not found/, err.message)
    refute spawned, 'must not spawn when the binary is missing'
  end

  it "raises Error when Thunderbird can't be started" do
    l = Launcher.new(thunderbird_bin: '/bin/sh', spawn: ->(_) { Status.new(7) })
    assert_match(/exit status 7/, assert_raises(Launcher::Error) { l.launch('/tmp/x.ics') }.message)

    l = Launcher.new(thunderbird_bin: '/bin/sh', spawn: ->(_) { raise Errno::ENOENT, 'setsid' })
    assert_match(/setsid/, assert_raises(Launcher::Error) { l.launch('/tmp/x.ics') }.message)
  end

  it "starts a Thunderbird that isn't running in its own session, without waiting for it or lending it our bundle" do
    Dir.mktmpdir do |dir|
      seen = File.join(dir, 'seen')
      thunderbird = File.join(dir, 'thunderbird')
      # Writes what it sees, then runs on, as a Thunderbird does.
      File.write(thunderbird, <<~SH, perm: 0o755)
        #!/bin/sh
        echo "$1|$BUNDLE_GEMFILE|$$|$(ps -o sid= -p $$ | tr -d ' ')|$HOME" > '#{seen}.tmp'
        mv '#{seen}.tmp' '#{seen}'
        exec sleep 5
      SH
      kept = ENV.fetch('HOME')
      ENV['HOME'] = dir # after Bundler took its copy of the environment
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      Launcher.new(thunderbird_bin: thunderbird).launch('mailto:a@x.com')
      took = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
      assert_operator took, :<, 3, 'waited for Thunderbird to quit'

      sleep 0.02 until File.exist?(seen) || Process.clock_gettime(Process::CLOCK_MONOTONIC) - started > 4
      arg, gemfile, pid, session, home = File.read(seen).chomp.split('|', -1)
      Process.kill('TERM', pid.to_i)
      assert_equal 'mailto:a@x.com', arg
      assert_empty gemfile
      assert_equal pid, session
      assert_equal dir, home
    ensure
      ENV['HOME'] = kept
    end
  end

  it 'names the profile to Thunderbird only when the caller picked it' do
    Dir.mktmpdir do |dir|
      thunderbird = File.join(dir, 'thunderbird')
      seen = File.join(dir, 'seen')
      File.write(thunderbird, "#!/bin/sh\nprintf '%s|' \"$@\" > '#{seen}.tmp'\nmv '#{seen}.tmp' '#{seen}'\n",
                 perm: 0o755)
      { override: "-profile|#{dir}|/x.eml|", xdg: '/x.eml|' }.each do |variant, args|
        profile = ThunderbirdDesktop::Profile.new(dir:, variant:)
        Launcher.new(profile:, thunderbird_bin: thunderbird).launch('/x.eml')
        100.times { File.exist?(seen) ? break : sleep(0.02) }
        assert_equal args, File.read(seen)
        File.delete(seen)
      end
    end
  end

  describe "with a Flatpak's profile" do
    # A stand-in for +flatpak+ on the PATH, which has only the ESR installed and
    # writes down what it is asked to run.
    around do |example|
      kept = ENV.fetch('PATH')
      Dir.mktmpdir do |dir|
        @seen = File.join(dir, 'seen')
        File.write(File.join(dir, 'flatpak'), <<~SH, perm: 0o755)
          #!/bin/sh
          [ "$1" = info ] && { [ "$2" = org.mozilla.thunderbird_esr ]; exit; }
          printf '%s|' "$@" > '#{@seen}.tmp'
          mv '#{@seen}.tmp' '#{@seen}'
        SH
        ENV['PATH'] = "#{dir}:#{kept}"
        example.run
      end
    ensure
      ENV['PATH'] = kept
    end

    def profile(id, variant) = ThunderbirdDesktop::Profile.new(dir: "/x/.var/app/#{id}/.thunderbird/p", variant:)

    it 'starts that Flatpak, naming the profile, by its path in the sandbox, only when the caller picked it' do
      { flatpak_esr: '/x.eml|', override: '-profile|/x/.thunderbird/p|/x.eml|' }.each do |variant, args|
        Launcher.new(profile: profile('org.mozilla.thunderbird_esr', variant)).launch('/x.eml')
        100.times { File.exist?(@seen) ? break : sleep(0.02) }
        assert_equal "run|org.mozilla.thunderbird_esr|#{args}", File.read(@seen)
        File.delete(@seen)
      end
    end

    it "raises Error when that Flatpak isn't installed, though another Thunderbird is" do
      launcher = Launcher.new(profile: profile('org.mozilla.Thunderbird', :flatpak_old))
      error = assert_raises(Launcher::Error) { launcher.launch('/x.eml') }
      assert_match(/org\.mozilla\.Thunderbird isn't installed/, error.message)
      refute File.exist?(@seen)
    end
  end
end
