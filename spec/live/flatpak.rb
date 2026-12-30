# frozen_string_literal: true

require 'open3'

# A Thunderbird from Flathub, for the live specs to run instead of the one on
# the PATH:
#
#   flatpak = Flatpak.new('org.mozilla.thunderbird_esr')
#   flatpak.root('/tmp/x')                 # => "/tmp/x/.var/app/org.mozilla.thunderbird_esr/.thunderbird"
#   bin = flatpak.write_launcher('/tmp/x') # a script, for Launcher's thunderbird_bin:
#
# Unlike a snap, it follows +HOME+, so it runs in a throwaway home beside the
# developer's own. Of that home it sees only its own folder, at the same path.
class Flatpak
  # @return [String] the app id.
  attr_reader :id

  # @param id [String]
  def initialize(id)
    @id = id
    # Found through HOME or XDG_DATA_HOME, which the specs are about to change.
    data = ENV.fetch('XDG_DATA_HOME', File.join(Dir.home, '.local/share'))
    @user_dir = ENV.fetch('FLATPAK_USER_DIR', File.join(data, 'flatpak'))
  end

  # @return [Hash{String => String}] what +flatpak+ needs to find the app from
  #   another home.
  def env = { 'FLATPAK_USER_DIR' => @user_dir }

  # @return [Boolean]
  def installed? = Open3.capture2e(env, 'flatpak', 'info', id).last.success?

  # @param home [String]
  # @return [String] its folder there, the only one it sees.
  def dir(home) = File.join(home, '.var/app', id)

  # @param home [String]
  # @return [String] where its +profiles.ini+ goes.
  def root(home) = File.join(dir(home), '.thunderbird')

  # @return [Array<String>] the command that starts it.
  def command = ['flatpak', 'run', id]

  # @param home [String]
  # @return [String] an executable that starts it.
  def write_launcher(home)
    path = File.join(home, 'thunderbird-flatpak')
    File.write(path, "#!/bin/sh\nexec #{command.join(' ')} \"$@\"\n", perm: 0o755)
    path
  end

  # @return [String] the home that the app gets, when started from here.
  # @raise [RuntimeError] when it doesn't start.
  def seen_home
    out, status = Open3.capture2('flatpak', 'run', '--command=printenv', id, 'HOME')
    raise "#{id} didn't start: #{status}" unless status.success?

    out.chomp
  end
end
