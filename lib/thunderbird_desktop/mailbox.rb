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
  # What it returns is what the sender wrote: unsanitized, and possibly hostile.
  #
  # Safe to share between threads: no state of its own, and {Gloda} locks.
  class Mailbox
    # @return [Array<String>] content types that need a key to read.
    ENCRYPTED_TYPES = %w[application/pkcs7-mime application/x-pkcs7-mime
                         application/pgp-encrypted multipart/encrypted].freeze

    # What a search found, and what it could not look into.
    #
    # @!attribute [r] hits
    #   @return [Array<Gloda::Mail::Hit>] best first, or newest first without a query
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
    # @param from [String, nil] a part of the author, as {Gloda::Mail#search}.
    # @param to [String, nil] a part of the recipients.
    # @param subject [String, nil] a part of the subject.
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
    # @return [Gloda::Mail::Message, nil] +nil+ when there is no such message.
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
    # @return [Gloda::Mail::Stats]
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

    # @param attachments [Array<Gloda::Attachment, ForwardedMail::Attachment>]
    # @param number [Integer] from 1; +Array#[]+ raises for one of 20 digits.
    # @return [Gloda::Attachment, ForwardedMail::Attachment, nil]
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

    # Not +part.decoded+, which puts U+FFFD for each byte that doesn't fit the
    # sender's charset, and leaves a text without one binary.
    #
    # @param part [::Mail::Part]
    # @return [String] as {Attachment#bytes}.
    # @raise [::Mail::UnknownEncodingType]
    def content_of(part)
      raw = part.body.decoded.b
      return raw unless part.text?

      text = transcoded(part)
      return text if text && !text.include?("\uFFFD")

      utf8 = raw.dup.force_encoding(Encoding::UTF_8)
      utf8.valid_encoding? ? utf8 : raw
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

    # @param message [Gloda::Mail::Message]
    # @param path [String] {Gloda::Attachment}'s +part+, e.g. +"1.2"+.
    # @return [::Mail::Part]
    def part_at(message, path)
      path.split('.').drop(1).reduce(::Mail.new(@store.message(message))) do |part, number|
        part.parts[number.to_i - 1] or
          raise NotStored, "the stored copy of this message doesn't match Thunderbird's index."
      end
    end
  end
end
