# frozen_string_literal: true

require 'mail'

module ThunderbirdDesktop
  # The user's mail: search it, read a hit, and open what is attached to it.
  #
  #   page = reader.mail.search(query: 'invoice', folder: 'Posteingang', limit: 15)
  #   page.hits.map(&:subject)      # => ["Payment reminder: invoice 4471", …], best first
  #   message = reader.mail.read(page.hits.first.id)
  #   message.attachments.map(&:name)                # => ["invoice-4471.pdf", "Fwd: terms.eml"]
  #   reader.mail.attachment(message.id, '1').bytes  # => "%PDF-1.7…"
  #   reader.mail.attachment(message.id, '2.1')      # the first attachment of the forwarded mail
  #   reader.mail.reply_to(message.id)               # whom a reply goes to
  #
  # The text it returns is as the sender wrote it, terminal escape sequences and
  # invisible characters included: {ThunderbirdDesktop} says more.
  #
  # Safe to share between threads: no state of its own, and {Gloda} locks.
  class Mailbox
    # @return [Array<String>] content types that need a key to read.
    ENCRYPTED_TYPES = %w[application/pkcs7-mime application/x-pkcs7-mime
                         application/pgp-encrypted multipart/encrypted].freeze

    # One search result.
    #
    # @!attribute [r] id
    #   @return [String] what {Mailbox#read} takes: the +Message-ID+ without its angle
    #     brackets, or +"gloda:7"+ for a message that has none, or one that
    #     looks like this and would open another message.
    # @!attribute [r] date
    #   @return [Time, nil]
    # @!attribute [r] from
    #   @return [String, nil] the author, name and address
    # @!attribute [r] to
    #   @return [String, nil] the +To+ recipients, without the +Cc+ ones
    # @!attribute [r] subject
    #   @return [String, nil] without its +Re:+, which Gloda drops
    # @!attribute [r] folder
    #   @return [String, nil] {MailFolder.path_of} the folder
    # @!attribute [r] snippet
    #   @return [String] empty for a message Thunderbird has only the headers of
    class Hit < Data.define(:id, :date, :from, :to, :subject, :folder, :snippet); end

    # One message in full.
    #
    # @!attribute [r] id
    #   @return [String] {Hit#id}
    # @!attribute [r] date
    #   @return [Time, nil]
    # @!attribute [r] from
    #   @return [String, nil] {Hit#from}
    # @!attribute [r] to
    #   @return [String, nil] {Hit#to}
    # @!attribute [r] subject
    #   @return [String, nil] {Hit#subject}
    # @!attribute [r] folder
    #   @return [String, nil] {Hit#folder}
    # @!attribute [r] folder_uris
    #   @return [Array<String>] the +folderURI+ of every folder holding a copy,
    #     +folder+'s own first; Gmail fans one message out over its labels
    # @!attribute [r] attachments
    #   @return [Array<AttachmentInfo>] in the order {Mailbox#attachment} numbers
    #     them; empty means "none" only when {#downloaded?}
    # @!attribute [r] body
    #   @return [String] decoded to plain text; Thunderbird keeps about 20,000
    #     characters of each part, see {#cut?}
    # @!attribute [r] downloaded
    #   @return [Boolean] see {#downloaded?}
    class Message < Data.define(:id, :date, :from, :to, :subject, :folder, :folder_uris, :attachments, :body,
                                :downloaded)
      # Whether Gloda saw the body. It parses the MIME only for a message in a
      # local folder or one whose IMAP body is offline; any other it indexes
      # from headers alone, leaving body and attachment names NULL, where a
      # parsed message without them has an empty string (+IndexMsg.sys.mjs+,
      # Thunderbird 159).
      #
      # @return [Boolean]
      def downloaded? = downloaded

      # Whether +body+ probably lacks the end of the mail, to tell the user so.
      # Its length is the only sign. A long HTML mail can be cut and not show it,
      # as its markup counted too, and several short parts can add up to the length
      # of a cut one.
      #
      # @return [Boolean]
      def cut? = Gloda.cut?(body)

      # @return [Boolean] whether the original has a +Message-ID+, by which
      #   its stored copy is found and a reply names it.
      def message_id? = !id.start_with?('gloda:')
    end

    # An attachment as a message lists it; {Mailbox#attachment} has its content.
    #
    # @!attribute [r] name
    #   @return [String] sender-authored
    # @!attribute [r] content_type
    #   @return [String] lowercased
    # @!attribute [r] size
    #   @return [Integer] decoded bytes, but +-1+ when unknown and meaningless
    #     for a +message/rfc822+ part (+0+ on IMAP, an unrelated number on a
    #     local store); display it, never enforce it
    # @!attribute [r] part
    #   @return [String] MIME part number, Thunderbird numbering: root +"1"+,
    #     children +"1.1"+, +"1.2"+, …
    # @!attribute [r] external
    #   @return [Boolean] whether the bytes live at a remote URL, not in the
    #     message
    class AttachmentInfo < Data.define(:name, :content_type, :size, :part, :external); end

    # What the index holds.
    #
    # @!attribute [r] messages
    #   @return [Integer] those a search can return, copies counted one by one
    # @!attribute [r] downloaded
    #   @return [Integer] how many of them Gloda saw the body of
    # @!attribute [r] folders
    #   @return [Integer]
    # @!attribute [r] never_indexed
    #   @return [Integer] how many of the folders Gloda skips
    # @!attribute [r] newest
    #   @return [Time, nil] the latest message's date
    class Stats < Data.define(:messages, :downloaded, :folders, :never_indexed, :newest); end

    # What a search found, and what it could not look into.
    #
    # @!attribute [r] hits
    #   @return [Array<Hit>] best first, or newest first without a query
    # @!attribute [r] more
    #   @return [Boolean] see {#more?}
    # @!attribute [r] excluded_folders
    #   @return [Array<MailFolder>] those of the name asked for that Thunderbird
    #     keeps out of its index
    # @!attribute [r] unsearched_trash
    #   @return [Array<String>] the accounts whose Trash isn't indexed, see
    #     {UnsearchedTrash}. On every page, as the hits don't tell: a search for
    #     a deleted mail usually still finds something else
    class Page < Data.define(:hits, :more, :excluded_folders, :unsearched_trash)
      # @return [Boolean] whether more matched than +limit+. Of a mail under
      #   many Gmail labels, copies can hide that there is more.
      def more? = more
    end

    # @param backend [Gloda::Mail]
    # @param profile [Profile] whose accounts own the folders, and whose offline
    #   store holds the attachments.
    def initialize(backend:, profile:)
      @backend = backend
      @profile = profile
      @store = MessageStore.new(profile:)
      @trash = UnsearchedTrash.new(backend:, profile:)
    end

    # Any word of the query may match, and the best matches come first; the
    # filters all have to. Without a query, it lists by the filters alone.
    #
    # @param query [String]
    # @param from [String, nil] a part of the author, in any case; no
    #   character is a wildcard.
    # @param to [String, nil] the same of the recipients, +Cc+ and +Bcc+ included.
    # @param subject [String, nil] the same of the subject.
    # @param after [Time, nil] inclusive.
    # @param before [Time, nil] inclusive.
    # @param folder [String, nil] a name {MailFolder#named?} knows; it may be
    #   that of several folders.
    # @param limit [Integer]
    # @return [Page]
    # @raise [EmptyIndex] when nothing was found because there is no mail in it.
    # @raise [UnknownFolder]
    # @raise [FolderNotIndexed] when no folder of that name is indexed.
    # @raise [Busy] when Thunderbird is busy and no copy of its index exists yet.
    # @raise [UnsupportedSchema]
    # @raise [UnreadableDatabase]
    def search(limit:, query: '', from: nil, to: nil, subject: nil, after: nil, before: nil, folder: nil)
      @backend.on_one_copy do
        wanted = folders_named(folder) if folder
        hits = @backend.search(query:, from:, to:, subject:, after:, before:, limit: limit + 1,
                               folder_uris: wanted&.map(&:uri))
        raise EmptyIndex if hits.empty? && @backend.stats.messages.zero?

        Page.new(hits: hits.first(limit), more: hits.size > limit, excluded_folders: wanted.to_a.reject(&:searched),
                 unsearched_trash: @trash.account_names)
      end
    end

    # @return [Array<MailFolder>] by account. Thunderbird knows its folders before
    #   their mail, so with an empty index their counts are 0.
    # @raise [EmptyIndex] when there is no index file.
    # @raise [Busy] as {#search}.
    # @raise [UnsupportedSchema]
    # @raise [UnreadableDatabase]
    def folders = MailFolder.all(backend: @backend, profile: @profile)

    # @param id [String] a hit's.
    # @return [Message, nil] +nil+ when there is no such message.
    # @raise [EmptyIndex] when there is no index file.
    # @raise [Busy] as {#search}.
    # @raise [UnsupportedSchema]
    # @raise [UnreadableDatabase]
    def read(id) = @backend.read(id)

    # @param id [String] a hit's.
    # @param all [Boolean] also address the original's other recipients.
    # @return [Reply, nil] +nil+ when there is no such message; its addresses are
    #   unvetted.
    # @raise [Error] as {Reply.for}.
    def reply_to(id, all: false) = Reply.for(id, backend: @backend, profile: @profile, all:)

    # What is in the index, to tell a missing mail from a missing mailbox.
    #
    # @return [Stats]
    # @raise [EmptyIndex] when there is no index file.
    # @raise [Busy] as {#search}.
    # @raise [UnsupportedSchema]
    # @raise [UnreadableDatabase]
    def stats = @backend.stats

    # One attachment and its content, by number:
    #
    #   attachment(id, '2')      # the second of Message#attachments
    #   attachment(id, '2.1')    # that one is a forwarded mail: the first of ForwardedMail#attachments
    #   attachment(id, '2.1.3')  # and so on, a forward deeper
    #
    # @param id [String] a hit's.
    # @param handle [String]
    # @return [Attachment, nil] +nil+ when there is no such message.
    # @raise [ArgumentError] when +handle+ isn't numbers with dots between them.
    # @raise [NoSuchAttachment]
    # @raise [UnreadableAttachment] when it is encrypted, detached, a link, in
    #   an unknown encoding, or a mail nested too deep.
    # @raise [NotDownloaded]
    # @raise [NoMessageId]
    # @raise [NotStored]
    # @raise [MessageStore::Error] when the store can't be read.
    # @raise [EmptyIndex] when there is no index file.
    # @raise [Busy] as {#search}.
    # @raise [UnsupportedSchema]
    # @raise [UnreadableDatabase]
    def attachment(id, handle)
      unless handle.match?(/\A[1-9]\d*(?:\.[1-9]\d*)*\z/)
        raise ArgumentError, "not an attachment's number: #{handle.inspect}"
      end

      message = @backend.read(id) or return
      raise NotDownloaded unless message.downloaded?

      first, *rest = handle.split('.').map(&:to_i)
      raise NoSuchAttachment, 'this message has no attachments.' if message.attachments.empty?

      listed = nth(message.attachments, first) or
        raise NoSuchAttachment.new("no attachment #{first} in this message.", attachments: message.attachments)
      raise UnreadableAttachment.new(first.to_s, :online) if listed.external

      # Gloda's type, which beats the part's own header.
      found = decode(first.to_s, listed.name, listed.content_type) { part_at(message, listed.part) }
      rest.reduce(found) { |forward, number| inside(forward, number) }
    end

    private

    # @param name [String]
    # @return [Array<MailFolder>] at least one of them searched.
    def folders_named(name)
      all = folders
      wanted = all.select { _1.named?(name) }
      return wanted if wanted.any?(&:searched)
      raise EmptyIndex if @backend.stats.messages.zero?

      raise wanted.empty? ? UnknownFolder.new(name, all) : FolderNotIndexed.new(wanted)
    end

    # @param attachments [Array<AttachmentInfo, ForwardedMail::Attachment>]
    # @param number [Integer] from 1; +Array#[]+ raises for one of 20 digits.
    # @return [AttachmentInfo, ForwardedMail::Attachment, nil]
    def nth(attachments, number) = (attachments[number - 1] if number <= attachments.size)

    # @param forward [Attachment]
    # @param number [Integer]
    # @return [Attachment] the attachment of that number in a forwarded mail.
    def inside(forward, number)
      handle = "#{forward.handle}.#{number}"
      unless forward.content_type == 'message/rfc822'
        raise NoSuchAttachment.new("attachment #{forward.handle} is not a forwarded email, " \
                                   "so it has no attachment #{handle}.",
                                   within: forward.handle)
      end

      attachments = ForwardedMail.parse(forward.bytes).attachments
      listed = nth(attachments, number) or
        raise NoSuchAttachment.new("no attachment #{handle} in the forwarded email #{forward.handle}.",
                                   within: forward.handle, attachments:)
      decode(handle, listed.name, listed.content_type) { listed.part }
    rescue ForwardedMail::TooDeep
      raise UnreadableAttachment.new(forward.handle, :too_deep)
    end

    # @param handle [String]
    # @param name [String]
    # @param content_type [String] lowercased.
    # @yieldreturn [::Mail::Part] asked for only when the type is a readable one.
    # @return [Attachment]
    # @raise [UnreadableAttachment]
    def decode(handle, name, content_type)
      raise UnreadableAttachment.new(handle, :encrypted) if ENCRYPTED_TYPES.include?(content_type)

      part = yield
      if part.mime_type == 'text/x-moz-deleted' || part.header['X-Mozilla-External-Attachment-URL']
        raise UnreadableAttachment.new(handle, :detached)
      end

      Attachment.new(handle:, name:, content_type:, bytes: content_of(part))
    rescue ::Mail::UnknownEncodingType
      raise UnreadableAttachment.new(handle, :undecodable)
    end

    # Not +part.decoded+ alone, which leaves a text without a charset binary, and
    # turns every accent of a mislabelled one into U+FFFD. A charset that reads
    # some of the non-ASCII is the right one, and only its few odd bytes are lost.
    #
    # @param part [::Mail::Part]
    # @return [String] as {Attachment#bytes}.
    # @raise [::Mail::UnknownEncodingType]
    def content_of(part)
      return MimeParts.source(part).gsub("\r\n", "\n") if part.multipart?

      raw = part.body.decoded.b
      return raw unless part.text?

      text = transcoded(part)
      return text if text && !text.include?("\uFFFD")

      text = nil unless text&.match?(/[^\u0000-\u007F\uFFFD]/)
      # ISO-2022-JP is ASCII bytes and escapes, which always pass for UTF-8.
      return text if text && raw.ascii_only? && raw.include?("\e")

      utf8 = raw.dup.force_encoding(Encoding::UTF_8)
      utf8.valid_encoding? ? utf8 : text || raw
    end

    # @param part [::Mail::Part]
    # @return [String, nil] its text in UTF-8, by the charset it names; +nil+
    #   when it names none, or one Ruby can't convert.
    def transcoded(part)
      text = part.decoded if part.charset
      text if text&.encoding == Encoding::UTF_8
    rescue EncodingError
      nil
    end

    # @param message [Message]
    # @param path [String] {AttachmentInfo}'s +part+, e.g. +"1.2"+.
    # @return [::Mail::Part] the file itself, of one that a Mac sent as two parts.
    def part_at(message, path)
      found = path.split('.').drop(1).reduce(::Mail.new(@store.message(message))) do |part, number|
        part && MimeParts.of(part)[number.to_i - 1]
      end
      found = MimeParts.mac_file(found) if found && MimeParts.apple_double?(found)
      found or raise NotStored, "the stored copy of this message doesn't match Thunderbird's index."
    end
  end
end
