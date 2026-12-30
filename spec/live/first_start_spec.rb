# frozen_string_literal: true

require 'tmpdir'
require_relative 'live_helper'

# This machine's own Thunderbird, started headless for the first time in a
# throwaway home. It checks what depends on who built and packaged it: that it
# starts, where its profile goes, whether its search is on, and that its empty
# index has every table and column the queries use. No mail is involved.
describe 'a first start of the installed Thunderbird' do
  # @return [Array<Integer>] pids of the Thunderbirds started in +home+.
  def started_in(home)
    dirs = Dir.glob('/proc/[0-9]*').select do |dir|
      File.read("#{dir}/comm").start_with?('thunderbird') &&
        File.binread("#{dir}/environ").split("\0").include?("HOME=#{home}")
    rescue SystemCallError # gone meanwhile, or another user's
      false
    end
    dirs.map { File.basename(_1).to_i }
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

  # Proves that a launch from here sees the throwaway home, with a stand-in for
  # Thunderbird: a mistake would open the developer's own profile.
  def assert_isolated
    seen = "#{@home}/seen"
    stand_in = "#{@home}/stand-in"
    File.write(stand_in, <<~SH, perm: 0o755)
      #!/bin/sh
      echo "$HOME|$XDG_CONFIG_HOME|$MOZ_HEADLESS" > '#{seen}.tmp' && mv '#{seen}.tmp' '#{seen}'
    SH
    ThunderbirdDesktop::Launcher.new(thunderbird_bin: stand_in).launch('')
    wait_for('stand-in', seconds: 5) { File.exist?(seen) }
    assert_equal "#{@home}|#{@home}/.config|1", File.read(seen).chomp
  end

  around do |example|
    Dir.mktmpdir('thunderbird-live-') do |home|
      @home = home
      kept = ENV.to_h
      ENV.update('HOME' => home, 'XDG_CONFIG_HOME' => "#{home}/.config", 'XDG_CACHE_HOME' => "#{home}/.cache",
                 'MOZ_HEADLESS' => '1', 'MOZ_CRASHREPORTER_DISABLE' => '1')
      example.run
    ensure
      ENV.replace(kept) if kept
      started_in(home).each { Process.kill('TERM', _1) }
      wait_for('end of Thunderbird', seconds: 20) { started_in(home).empty? }
    end
  end

  it 'gives a profile this gem finds and can read' do
    assert_isolated
    roots = { apt: "#{@home}/.thunderbird", xdg: "#{@home}/.config/thunderbird" }
    began = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    ThunderbirdDesktop::Launcher.new.launch('mailto:nobody@example.com')
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - began, :<, 5, 'the launch waited for Thunderbird'

    profile = wait_for('profile with an index') do
      found = begin
        ThunderbirdDesktop::Profile.discover(roots:)
      rescue ThunderbirdDesktop::ProfileError
        nil # profiles.ini half written
      end
      found if found&.gloda? && File.file?(File.join(found.dir, 'compatibility.ini'))
    end
    # Fedora ships the search off, and says so only in the program's folder.
    fedora = File.file?('/usr/lib64/thunderbird/defaults/pref/all-redhat.js')
    assert_equal(fedora ? :off : :on, profile.gloda_setting)
    refute profile.mail_account?

    reader = ThunderbirdDesktop.open(profile:, cache_dir: "#{@home}/snapshot")
    health = wait_for('settled index') do
      reader.health
    rescue ThunderbirdDesktop::Busy, ThunderbirdDesktop::UnsupportedSchema
      nil # its tables are still being made
    end
    puts "Thunderbird #{health.thunderbird_version}, #{profile.variant} root, search #{health.search_setting}, " \
         "Gloda schema #{health.schemas[:mail]}, calendar schema #{health.schemas[:calendar] || 'none yet'}"
    assert_equal [:empty, 0, 0], [health.index, health.messages, health.events]
    assert_raises(ThunderbirdDesktop::EmptyIndex) { reader.mail.search(query: 'invoice', limit: 5) }
    assert_raises(ThunderbirdDesktop::EmptyIndex) { reader.contacts.resolve('jon', limit: 5) }
    assert_nil reader.contacts.domains_sent_to(['example.com'])
    assert_nil reader.mail.read('nobody@example.com')
    reader.mail.folders
    reader.close

    # Below the EmptyIndex, for the columns the queries name.
    gloda = ThunderbirdDesktop::Gloda.new(gloda_path: profile.gloda_path, cache_dir: "#{@home}/snapshot")
    mail = ThunderbirdDesktop::Gloda::Mail.new(gloda:)
    assert_empty mail.search(query: 'invoice', limit: 5, from: 'a', to: 'b', subject: 'c', after: Time.at(0),
                             before: Time.now)
    assert_empty mail.search(query: '', limit: 5)
    gloda.close
  end
end
