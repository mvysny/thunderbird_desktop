# frozen_string_literal: true

# Every live spec requires this file first. It stops the whole run, with a
# failing exit status, when a program the live specs need isn't installed or
# can't run: skipping instead would look like a pass. CONTRIBUTING.md
# "Developing" lists the same packages.

abort "The live specs can't run as root: dovecot refuses to." if Process.uid.zero?

require 'etc'
require 'fileutils'
require 'tmpdir'
require_relative 'flatpak'
require_relative 'marionette'

# Runs this machine's own Thunderbird, headless, in a home that is thrown away
# after each example:
#
#   include LiveThunderbird
#
#   it 'opens a mail' do
#     profile = profile_with_account
#     ThunderbirdDesktop::Launcher.new(profile:).launch('mailto:a@x.example')
#     wait_for('compose window') { windows(profile).find { _1['type'] == 'msgcompose' } }
#   end
#
# == A snap's home can't be a temporary folder
#
# snapd takes the home from the user database and ignores +HOME+, so the snap
# would open the developer's own profile. The snap therefore runs only where the
# real home is a throwaway one: with +CI+ set, and no Thunderbird data in it.
#
# == A Flatpak
#
# +THUNDERBIRD_FLATPAK=org.mozilla.thunderbird_esr+ runs that {Flatpak} instead,
# even beside another Thunderbird.
module LiveThunderbird
  # @param program [String]
  # @return [String, nil] its path, when it's on the PATH.
  def self.which(program)
    ENV.fetch('PATH', '').split(File::PATH_SEPARATOR).map { File.join(_1, program) }
       .find { File.file?(_1) && File.executable?(_1) }
  end

  # @return [Flatpak, nil] the one to test, when it isn't the installed Thunderbird.
  FLATPAK = ENV['THUNDERBIRD_FLATPAK'].to_s.empty? ? nil : Flatpak.new(ENV.fetch('THUNDERBIRD_FLATPAK'))

  # @return [String] the program that starts it.
  PROGRAM = FLATPAK ? 'flatpak' : 'thunderbird'

  # Program => the Fedora package it comes in.
  NEEDED = { PROGRAM => PROGRAM, 'dovecot' => 'dovecot', 'setsid' => 'util-linux' }.freeze

  missing = NEEDED.reject { |program, _| which(program) }
  unless missing.empty?
    abort "The live specs need #{missing.keys.join(', ')}, not found on PATH. On Fedora:\n  " \
          "sudo dnf install #{missing.values.join(' ')}\nSee CONTRIBUTING.md, \"Developing\"."
  end

  if FLATPAK && !FLATPAK.installed?
    abort "The Flatpak #{FLATPAK.id} isn't installed:\n  flatpak install --user flathub #{FLATPAK.id}\n" \
          'See CONTRIBUTING.md, "On the Flatpak".'
  end

  # @return [Boolean] whether a Thunderbird snap is installed, even beside
  #   another: Ubuntu's deb is a script that starts the snap.
  SNAP = !FLATPAK && %w[/snap/bin /var/lib/snapd/snap/bin].any? { File.exist?(File.join(_1, 'thunderbird')) }

  # What a snap's Thunderbird leaves in the home, or it or {#roots} would pick a
  # profile up from.
  SNAP_DATA = %w[snap/thunderbird .thunderbird .config/thunderbird].map { File.join(Dir.home, _1) }.freeze

  if SNAP && !ENV['CI']
    abort "The installed Thunderbird is a snap, which uses the real home whatever HOME says.\nThe live specs " \
          'would open your own profile and delete it. On a throwaway machine, set CI=1.'
  end

  if SNAP && Dir.home != Etc.getpwuid.dir
    abort "HOME is #{Dir.home}, but the snap uses #{Etc.getpwuid.dir} whatever HOME says.\nThe live specs would " \
          'look for your own profile in the wrong home, and open it. Unset HOME.'
  end

  # @param home [String]
  # @return [Hash{Symbol => Object}] what {Testbed.start} needs for a Flatpak.
  def self.confinement(home)
    FLATPAK ? { command: FLATPAK.command, env: FLATPAK.env, profile_dir: "#{FLATPAK.dir(home)}/profile" } : {}
  end

  # An IMAP account nobody serves, as Thunderbird opens no draft without one, and
  # no first-run page or question.
  ACCOUNT = {
    'mail.accountmanager.accounts' => 'account1,account2',
    'mail.accountmanager.defaultaccount' => 'account2',
    'mail.accountmanager.localfoldersserver' => 'server1',
    'mail.account.account1.server' => 'server1',
    'mail.server.server1.type' => 'none',
    'mail.server.server1.hostname' => 'Local Folders',
    'mail.server.server1.name' => 'Local Folders',
    'mail.server.server1.userName' => 'nobody',
    'mail.account.account2.server' => 'server2',
    'mail.account.account2.identities' => 'id1',
    'mail.server.server2.type' => 'imap',
    'mail.server.server2.hostname' => '127.0.0.1',
    'mail.server.server2.port' => 1,
    'mail.server.server2.name' => 'me@x.example',
    'mail.server.server2.userName' => 'me',
    'mail.server.server2.login_at_startup' => false,
    'mail.server.server2.check_new_mail' => false,
    'mail.identity.id1.fullName' => 'Me',
    'mail.identity.id1.useremail' => 'me@x.example',
    'mail.identity.id1.valid' => true,
    'mail.identity.id1.smtpServer' => 'smtp1',
    'mail.smtpservers' => 'smtp1',
    'mail.smtp.defaultserver' => 'smtp1',
    'mail.smtpserver.smtp1.hostname' => '127.0.0.1',
    'mail.smtpserver.smtp1.port' => 1,
    'mail.shell.checkDefaultClient' => false,
    'mailnews.start_page.enabled' => false,
    'datareporting.policy.dataSubmissionPolicyBypassNotification' => true,
    'marionette.port' => 0 # any free one, written to MarionetteActivePort
  }.freeze

  # Every open window: its type, and a compose window's fields or the texts of a
  # main window's tabs.
  WINDOWS_JS = <<~JS
    resolve([...Services.wm.getEnumerator(null)].map((w) => {
      const type = w.document.documentElement.getAttribute("windowtype");
      if (type == "msgcompose") {
        const fields = Cc["@mozilla.org/messengercompose/composefields;1"].createInstance(Ci.nsIMsgCompFields);
        w.Recipients2CompFields?.(fields);
        return { type, to: fields.to, bcc: fields.bcc, subject: w.document.getElementById("msgSubject")?.value,
                 references: w.gMsgCompose?.compFields?.references,
                 body: w.GetCurrentEditor?.()?.outputToString("text/plain", 4) };
      }
      const tabs = w.document.getElementById("tabmail")?.tabInfo ?? [];
      return { type, tabs: tabs.map((tab) => ({ url: tab.browser?.currentURI?.spec,
                                                text: tab.browser?.contentDocument?.body?.innerText })) };
    }));
  JS

  # @param example_group [Class]
  def self.included(example_group)
    example_group.around { |example| in_throwaway_home { example.run } }
  end

  # @return [String] the home that Thunderbird uses.
  attr_reader :home

  # @return [String] a folder for the copies of its databases.
  attr_reader :cache_dir

  # @return [Hash{Symbol => String}] {ThunderbirdDesktop::Profile.default_roots}
  #   in {#home}, which differs from the one this program was started in.
  def roots
    { snap: "#{home}/snap/thunderbird/common/.thunderbird",
      snap_xdg: "#{home}/snap/thunderbird/current/.config/thunderbird",
      apt: "#{home}/.thunderbird", xdg: "#{home}/.config/thunderbird",
      **ThunderbirdDesktop::Profile::FLATPAK_IDS.transform_values { |id| Flatpak.new(id).root(home) } }
  end

  # @return [ThunderbirdDesktop::Launcher] of the Thunderbird under test, before
  #   it has a profile.
  def launcher
    unborn = ThunderbirdDesktop::Profile.new(dir: "#{FLATPAK.root(home)}/none", variant: :flatpak) if FLATPAK
    ThunderbirdDesktop::Launcher.new(profile: unborn)
  end

  # @param seconds [Integer]
  # @return [Object] the block's first truthy value.
  def wait_for(what, seconds: 60)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + seconds
    loop do
      found = yield and return found
      flunk "no #{what} after #{seconds} s" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
      sleep 0.2
    end
  end

  # Starts Thunderbird for the first time, and waits until it has a profile.
  #
  # @param arg [String]
  # @return [ThunderbirdDesktop::Profile]
  def first_start(arg = 'mailto:nobody@example.com')
    thunderbird = launcher
    began = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    thunderbird.launch(arg)
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - began, :<, 5, 'the launch waited for Thunderbird'
    wait_for('profile with an index') do
      found = begin
        ThunderbirdDesktop::Profile.discover(roots:)
      rescue ThunderbirdDesktop::ProfileError
        nil # profiles.ini half written
      end
      found if found&.gloda? && File.file?(File.join(found.dir, 'compatibility.ini'))
    end
  end

  # @return [ThunderbirdDesktop::Profile] with {ACCOUNT}; its Thunderbird is
  #   stopped, and the next one can be asked for its {#windows}.
  def profile_with_account
    profile = first_start
    stop
    File.write(File.join(profile.dir, 'user.js'),
               ACCOUNT.map { |name, value| "user_pref(#{name.to_json}, #{value.to_json});\n" }.join)
    # Not before: without {ACCOUNT}'s port it takes a fixed one, and of two
    # Thunderbirds started at the same time, one quits.
    ENV['MOZ_MARIONETTE'] = '1'
    profile
  end

  # @param profile [ThunderbirdDesktop::Profile]
  # @return [Array<Hash{String => Object}>] see {WINDOWS_JS}; empty while
  #   Thunderbird still starts.
  def windows(profile)
    port = File.join(profile.dir, 'MarionetteActivePort')
    File.size?(port) ? Marionette.run(File.read(port).to_i, WINDOWS_JS) : []
  rescue Errno::ECONNREFUSED, Errno::ECONNRESET # an earlier start's port, or not ready
    []
  end

  # @return [void]
  def stop
    pids.each { Process.kill('TERM', _1) }
    wait_for('end of Thunderbird', seconds: 20) { pids.empty? }
  end

  private

  # @return [Array<Integer>] of the Thunderbirds started in {#home}.
  def pids
    dirs = Dir.glob('/proc/[0-9]*').select do |dir|
      next unless File.read("#{dir}/comm").start_with?('thunderbird')

      env = File.binread("#{dir}/environ").split("\0")
      # A snap's own HOME is a folder of its own.
      (env.find { _1.start_with?('SNAP_REAL_HOME=') } || env.find { _1.start_with?('HOME=') })&.end_with?("=#{home}")
    rescue SystemCallError # gone meanwhile, or another user's
      false
    end
    dirs.map { File.basename(_1).to_i }
  end

  # @return [void]
  def in_throwaway_home(&)
    kept = ENV.to_h
    ENV.update('MOZ_HEADLESS' => '1', 'MOZ_CRASHREPORTER_DISABLE' => '1',
               'MOZ_REMOTE_ALLOW_SYSTEM_ACCESS' => '1')
    Dir.mktmpdir('thunderbird-live-cache-') do |dir|
      @cache_dir = dir
      SNAP ? in_real_home(&) : in_temporary_home(&)
    end
  ensure
    ENV.replace(kept)
  end

  # @return [void]
  def in_temporary_home
    Dir.mktmpdir('thunderbird-live-') do |home|
      @home = home
      ENV.update('HOME' => home, 'XDG_CONFIG_HOME' => "#{home}/.config", 'XDG_CACHE_HOME' => "#{home}/.cache",
                 **(FLATPAK ? FLATPAK.env : {}))
      assert_isolated
      yield
    ensure
      stop
    end
  end

  # @return [void]
  def in_real_home
    @home = Dir.home
    there = SNAP_DATA.select { File.exist?(_1) || File.symlink?(_1) }
    # Before the ensure below, which deletes them.
    flunk "Thunderbird data in this home already: #{there.join(', ')}" unless there.empty?

    begin
      yield
    ensure
      stop
      FileUtils.rm_rf(SNAP_DATA)
    end
  end

  # Proves that a launch from here sees the throwaway home, with a stand-in for
  # Thunderbird: a mistake would open the developer's own profile.
  def assert_isolated
    seen = "#{home}/seen"
    stand_in = "#{home}/stand-in"
    File.write(stand_in, <<~SH, perm: 0o755)
      #!/bin/sh
      echo "$HOME|$XDG_CONFIG_HOME|$MOZ_HEADLESS" > '#{seen}.tmp' && mv '#{seen}.tmp' '#{seen}'
    SH
    ThunderbirdDesktop::Launcher.new(thunderbird_bin: stand_in).launch('')
    wait_for('stand-in', seconds: 5) { File.exist?(seen) }
    assert_equal "#{home}|#{home}/.config|1", File.read(seen).chomp
    # The stand-in isn't confined, so Flatpak is asked too.
    assert_equal home, FLATPAK.seen_home if FLATPAK
  end
end
