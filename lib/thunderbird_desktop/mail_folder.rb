# frozen_string_literal: true

module ThunderbirdDesktop
  # One folder of the mailbox, and every name the user may call it by:
  #
  #   folders = MailFolder.all(backend: gloda_mail, profile: profile)
  #   folders.map { [_1.path, _1.also, _1.messages, _1.searched] }
  #   # => [["INBOX", ["Posteingang"], 1204, true],
  #   #     ["Gesendet", ["sent"], 95, true],
  #   #     ["Papierkorb", ["trash"], 0, false]]
  #   folders.select { _1.named?('posteingang') }.map(&:uri)
  #   # => ["imap://alex%40novak.example@127.0.0.1/INBOX"]
  #
  # {#named?} accepts +path+ and every name in +also+, so what a listing or a
  # search result shows can be passed back.
  #
  # == Implementation details
  #
  # Gloda's name is only an extra one, never what is shown first: it is the
  # name in Thunderbird's language on the day the folder was first indexed,
  # and stays so after a rename or a language change. The URI is always
  # current. +design/thunderbird.md+, +folderLocations+.
  #
  # Sent goes by +prefs.js+ as well as by Gloda's priority, which a Sent
  # folder the user took out of the index has lost.
  #
  # @!attribute [r] uri
  #   @return [String] Gloda's +folderURI+
  # @!attribute [r] account
  #   @return [String] as Thunderbird's folder pane names it
  # @!attribute [r] path
  #   @return [String] see {.path_of}
  # @!attribute [r] also
  #   @return [Array<String>] its other names: its role in any language
  #     (+"sent"+, +"trash"+; an inbox's path is its role already), then
  #     Gloda's own name for it
  # @!attribute [r] role
  #   @return [Symbol, nil] +:inbox+, +:sent+, +:trash+ or +nil+. Not junk:
  #     nothing in Gloda says which folder that is
  # @!attribute [r] messages
  #   @return [Integer] how many a search can return, copies in other folders
  #     not deduped
  # @!attribute [r] searched
  #   @return [Boolean] false when Thunderbird keeps it out of Gloda
  class MailFolder < Data.define(:uri, :account, :path, :also, :role, :messages, :searched)
    # Every folder Gloda knows, by account, in the order Thunderbird first
    # indexed them.
    #
    # @param backend [Gloda::Mail]
    # @param profile [Profile] whose +prefs.js+ names the accounts and their Trash.
    # @return [Array<MailFolder>]
    # @raise [Busy] when Thunderbird is busy and no copy of its index exists yet.
    # @raise [EmptyIndex] when there is no index file.
    def self.all(backend:, profile:)
      accounts = Accounts.read(profile)
      # A renamed folder has a second row under the same URI; Thunderbird
      # goes by the newer one, and the older keeps its old priority.
      folders = backend.folders.group_by(&:uri).map do |uri, rows|
        priority = rows.last.priority
        path = path_of(uri)
        role = if accounts.trash?(uri) then :trash
               elsif priority == Gloda::Contacts::SENT_PRIORITY || accounts.sent?(uri) then :sent
               elsif path.casecmp?('inbox') then :inbox
               end
        new(uri:, account: account_of(uri, accounts), path:, also: other_names(uri, path, role, rows), role:,
            messages: rows.sum(&:messages), searched: priority != Gloda::Mail::NEVER_INDEXED)
      end
      folders.group_by(&:account).values.flatten
    end

    # The folder's name on the server, parents included.
    #
    #   path_of('imap://me%40x.example@imap.x.example/[Gmail]/All Mail')  # => "[Gmail]/All Mail"
    #   path_of('imap://me@imap.x.example/&AN0-')                         # => "Ý"
    #
    # @param uri [String, nil] a Gloda +folderURI+.
    # @return [String, nil] +nil+ for +nil+.
    def self.path_of(uri)
      return if uri.nil?

      path = raw_path(uri)
      uri.start_with?('imap:') ? decode_utf7(path) : path
    end

    # @param uri [String]
    # @return [String] the path, not yet decoded from IMAP's own encoding.
    def self.raw_path(uri) = Accounts.decode_uri(uri[%r{\A\w+://[^/]*/(.+)\z}m, 1] || uri)
    private_class_method :raw_path

    # IMAP's modified UTF-7 (RFC 3501, 5.1.3). A server that names its
    # folders in UTF-8 may have a bare "&" there, so what doesn't decode
    # stays as it is.
    #
    # @param text [String]
    # @return [String]
    def self.decode_utf7(text)
      text.gsub(/&([A-Za-z0-9+,]*)-/) do |raw|
        code = Regexp.last_match(1)
        next '&' if code.empty?

        base64 = code.tr(',', '/')
        utf16 = base64.ljust((base64.size + 3) / 4 * 4, '=').unpack1('m0')
        utf16.force_encoding(Encoding::UTF_16BE).encode(Encoding::UTF_8)
      rescue ArgumentError, EncodingError
        raw
      end
    end
    private_class_method :decode_utf7

    # @param uri [String]
    # @param accounts [Accounts]
    # @return [String] for an account no longer in +prefs.js+, its login.
    def self.account_of(uri, accounts)
      server = accounts.server_for(uri)
      server&.values_at('name', 'userName')&.compact&.first ||
        Accounts.decode_uri(uri[%r{\A\w+://([^@/]+)}, 1] || uri)
    end
    private_class_method :account_of

    # @param uri [String]
    # @param path [String]
    # @param role [Symbol, nil]
    # @param rows [Array<Gloda::Mail::FolderRow>] those of +uri+.
    # @return [Array<String>] without those that only repeat the path, or
    #   its last part, or spell that part in IMAP's encoding, as Gloda
    #   sometimes does.
    def self.other_names(uri, path, role, rows)
      known = [path, leaf(path), leaf(raw_path(uri))].map { fold(_1) }
      [role&.to_s, *rows.map(&:name)].compact.uniq { fold(_1) }.reject { known.include?(fold(_1)) }
    end
    private_class_method :other_names

    # @param path [String]
    # @return [String]
    def self.leaf(path) = path.split('/').last || path

    # @param name [String]
    # @return [String] +name+ as names are compared: SQLite's own +NOCASE+
    #   would know only ASCII.
    def self.fold(name) = name.unicode_normalize(:nfc).downcase(:fold)

    # Whether +name+ is the path, its last part or one of {#also}, in any case.
    #
    # @param name [String] as the user spelled it.
    # @return [Boolean]
    def named?(name)
      wanted = self.class.fold(name.strip.delete_prefix('/').delete_suffix('/'))
      [path, self.class.leaf(path), *also].any? { self.class.fold(_1) == wanted }
    end
  end
end
