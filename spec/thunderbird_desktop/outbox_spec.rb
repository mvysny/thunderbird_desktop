# frozen_string_literal: true

require 'tmpdir'

describe ThunderbirdDesktop::Outbox do
  # @return [String] where a profile of this kind has its drafts staged
  def dir(profile_dir, variant)
    described_class.new(profile: ThunderbirdDesktop::Profile.new(dir: profile_dir, variant:), name: 'my-outbox').dir
  end

  it "is in the profile of an unconfined Thunderbird, and in a snap's own folder" do
    assert_equal '/home/x/p/my-outbox', dir('/home/x/p', :override)
    assert_equal '/home/x/.config/thunderbird/p/my-outbox', dir('/home/x/.config/thunderbird/p', :xdg)
    flatpak = '/home/x/.var/app/org.mozilla.thunderbird/.thunderbird/p'
    assert_equal "#{flatpak}/my-outbox", dir(flatpak, :flatpak)
    # The snap can't read a hidden folder of the home, but always its own.
    common = File.join(File.dirname(ThunderbirdDesktop::Profile::SNAP_ROOT), 'my-outbox')
    assert_equal common, dir('/home/x/snap/thunderbird/common/.thunderbird/p', :snap)
    assert_equal common, dir('/home/x/snap/thunderbird/current/.config/thunderbird/p', :snap_xdg)
  end

  it 'writes nothing until a draft is staged, and deletes only its own on close' do
    Dir.mktmpdir do |home|
      profile = ThunderbirdDesktop::Profile.new(dir: home, variant: :override)
      outbox, other = Array.new(2) { described_class.new(profile:, name: 'my-outbox') }
      assert_empty Dir.children(home)

      path = outbox.stage('BEGIN:VCALENDAR', 'ics')
      kept = other.stage('X-Unsent: 1', 'eml')
      assert_equal 'BEGIN:VCALENDAR', File.read(path)
      assert_match(%r{/my-outbox/handoff-\h{16}\.ics\z}, path)
      assert_equal 0o700, File.stat(outbox.dir).mode & 0o777

      2.times { outbox.close }
      refute File.exist?(path)
      assert File.exist?(kept)
    end
  end
end
