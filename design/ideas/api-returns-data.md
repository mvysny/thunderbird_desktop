# Return data, not hashes, and say in types what went wrong

The classes came out of pikuri as they were. Three things keep a caller doing the gem's work: results
are hashes, so a renamed key fails far from its cause; a search doesn't say what it left out; and only
three errors have a class. pikuri-thunderbird's `MailSearch.run_search` shows the cost: it looks the
folder up, tells an empty index from no match, and lists the folders left out. A bug there still takes a
fix in pikuri, which the split was meant to end.

## Sketch

```ruby
profile = ThunderbirdDesktop::Profile.discover        # nil: no Thunderbird; raises AmbiguousProfile
reader  = ThunderbirdDesktop.open(profile:, cache_dir:)

reader.health
# => Health(profile:, thunderbird_version: '162.0', search_setting: :on | :off | :unknown,
#           index: :absent | :empty | :present, messages: 1204, newest: Time, schemas: {...})

page = reader.mail.search(query: 'invoice', from: nil, to: nil, subject: nil,
                          after: Time, before: Time, folder: 'Posteingang', limit: 15)
page.hits               # => [Hit(id:, date:, from:, to:, subject:, folder:, snippet:), ...]
page.more?              # => true
page.excluded_folders   # => [Folder, ...] that the name matched, but Thunderbird doesn't index
page.unsearched_trash   # => ["alex@novak.example"]

reader.mail.folders                      # => [Folder(account:, path:, also:, role:, messages:, searched:)]
reader.mail.read(id)                     # => Message, or nil
reader.mail.reply_to(id, all: false)     # => Reply(from:, to:, cc:, subject:, thread:, author:, own:), or nil
reader.mail.attachment(id, '2.1')        # => Attachment(name:, content_type:, bytes:)

reader.contacts.resolve('jon', limit: 5)
reader.contacts.domains_sent_to(['acme.com'])   # nil: no sent mail indexed
reader.identities_for(folder_uris)              # who a reply is from

reader.calendar.search(query:, after:, before:, recurring:, limit:)
reader.calendar.read(event_id)
reader.close

drafts = ThunderbirdDesktop::Drafts.new(profile:, outbox: 'my-app-outbox')
drafts.mail(to:, cc:, bcc:, subject:, body:)
drafts.reply(from:, to:, cc:, subject:, thread:, body:)
drafts.event(title:, start:, finish:, all_day:, location:, description:)
drafts.close                                    # deletes the files it staged
```

- **Every error is a `ThunderbirdDesktop::Error`**: `AmbiguousProfile`, `Busy` (now `TornError`),
  `EmptyIndex`, `UnknownFolder` and `FolderNotIndexed` (both carrying the folders), `UnsupportedSchema`,
  beside `NotDownloaded`, `NotStored` and `NoMessageId`, which are there. Each message can be shown to a user;
  a caller that talks to a model words its own.
- **`EmptyIndex` is an error, not an empty page**: "nothing found" would claim something about mail that
  nobody could see.
- **`health` is cheap.** It never builds the full-text index. Puri's setup checks open a snapshot by hand
  today for that very reason, and would be its first user.
- **`reply_to` is `Reply.for`**, which is there, and only needs `reader.mail` to call it. Its value goes on to
  `Drafts#reply` with a body. The caller vets the addresses, and decides whether to answer the user's own mail
  (`own?`).
- **The walk to an attachment moves here**, out of pikuri's `MailAttachmentRead.descend`: by handle, into a
  forward of a forward, with a detached or encrypted part as a typed error.
- **Reading and drafting stay apart**, so a program that only reads never writes beside the profile.

## Order

`Data` for the hashes first, one class at a time, with pikuri-thunderbird switched in step (it follows this
repo's master); then the page and the errors; then `open`, `health` and `Drafts` over them.

## Open

- `Q_trash_on_every_page`: is `unsearched_trash` on every page right, or should the caller ask? It reads
  `prefs.js` on each search.
- `Q_close`: a `Gloda` needs two calls, `close` and `delete_snapshot`, since a co-owner may still be served
  from the copy while Thunderbird is busy. Can `reader.close` do both, as one reader has one owner?
