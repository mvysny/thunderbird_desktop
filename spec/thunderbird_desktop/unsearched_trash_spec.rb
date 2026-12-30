# frozen_string_literal: true

require 'tmpdir'

describe ThunderbirdDesktop::UnsearchedTrash do
  # A profile that also has Local Folders, which {FakeProfile} doesn't write.
  around do |example|
    Dir.mktmpdir do |dir|
      @fake = ThunderbirdDesktop::Testing::FakeProfile.new(File.join(dir, 'profile'))
      @cache_dir = File.join(dir, 'cache')
      @local = File.join(@fake.profile.dir, 'Mail', 'Local Folders')
      FileUtils.mkdir_p(@local)
      File.write(@fake.profile.prefs_path, <<~JS, mode: 'a')
        user_pref("mail.server.server2.type", "none");
        user_pref("mail.server.server2.hostname", "Local Folders");
        user_pref("mail.server.server2.userName", "nobody");
        user_pref("mail.server.server2.name", "Local Folders");
        user_pref("mail.server.server2.directory-rel", "[ProfD]Mail/Local Folders");
      JS
      never_indexed('mailbox://nobody@Local%20Folders/Trash')
      example.run
    end
  end

  def never_indexed(uri)
    SQLite3::Database.new(@fake.profile.gloda_path) do |db|
      db.execute('INSERT INTO folderLocations(folderURI, name, indexingPriority) VALUES (?,?,?)',
                 [uri, uri.split('/').last, ThunderbirdDesktop::Gloda::Mail::NEVER_INDEXED])
    end
  end

  def account_names
    gloda = ThunderbirdDesktop::Gloda.new(gloda_path: @fake.profile.gloda_path, cache_dir: @cache_dir)
    described_class.new(backend: ThunderbirdDesktop::Gloda::Mail.new(gloda:), profile: @fake.profile).account_names
  ensure
    gloda&.close
  end

  it 'names an IMAP account though nothing of its Trash is stored, but not for an empty local Trash' do
    assert_equal ['me@example.com'], account_names
    File.write(File.join(@local, 'Trash'), '')
    assert_equal ['me@example.com'], account_names
  end

  it 'names Local Folders once there is mail in its Trash' do
    File.write(File.join(@local, 'Trash'), "From - x\r\nSubject: Gone\r\n\r\n")
    assert_equal ['me@example.com', 'Local Folders'], account_names
  end

  it 'names no account for its Junk, which is better left out' do
    @fake.folder('Trash', searched: true)
    @fake.folder('Junk')
    assert_empty account_names
  end

  it 'leaves out the Trash of an account removed since, whose folders the index still has' do
    @fake.folder('Trash', searched: true)
    never_indexed('imap://old%40gone.example@imap.gone.example/Trash')
    assert_empty account_names
  end
end
