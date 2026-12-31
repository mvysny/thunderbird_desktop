# thunderbird_desktop

Work with the Thunderbird on your computer from Ruby: search and read its mail, contacts and
calendars, and open a new mail, a reply or an event in it for you to review. It works through
Thunderbird's own files and command line. It never touches the network, never sends or imports
anything itself, and never changes Thunderbird's own data.

Its API still changes: before 1.0, a breaking change bumps the minor version, and the
[`CHANGELOG.md`](CHANGELOG.md) says how to migrate. It grew in
[pikuri](https://github.com/mvysny/pikuri), whose `pikuri-thunderbird` makes tools for an AI agent of
it; this gem knows nothing of LLMs. Where it is heading: [`design/ideas/`](design/ideas/).

## Try it

```ruby
gem 'thunderbird_desktop', '~> 0.1.0' # in your Gemfile, or: gem install thunderbird_desktop
```

```ruby
require 'thunderbird_desktop'

profile = ThunderbirdDesktop::Profile.discover or abort 'no Thunderbird here'
reader = ThunderbirdDesktop.open(profile:, cache_dir: '~/.cache/my-app')
drafts = ThunderbirdDesktop::Drafts.new(profile:, outbox: 'my-app-outbox')

reader.mail.search(query: 'invoice', limit: 5).hits.each { |hit| puts "#{hit.date}  #{hit.from}  #{hit.subject}" }

# When your program exits:
reader.close # deletes its copies of Thunderbird's databases
drafts.close # deletes the files of its drafts
```

## What it can do

With the `reader` and `drafts` from above. Every option, field and error is in the doc comments, in
[`lib/thunderbird_desktop/`](lib/thunderbird_desktop/).

### Search mail

```ruby
page = reader.mail.search(query: 'invoice', from: 'mira', after: Time.new(2026, 11, 1), limit: 10)
page.hits.each { |hit| puts "#{hit.date}  #{hit.from}  #{hit.subject}  #{hit.snippet}" } # best first
page.more?            # whether the limit cut some off
page.unsearched_trash # the accounts whose Trash was not searched, for the user to know

reader.mail.search(folder: 'Inbox', limit: 10) # without a query: the newest
reader.mail.folders.map(&:path)
```

### Read a mail and its attachments

```ruby
message = reader.mail.read(page.hits.first.id)
puts message.subject, message.body         # plain text, also of an HTML mail
message.cut?                               # whether the end is probably missing: Thunderbird keeps some 20,000 characters
message.attachments.map(&:name)            # => ["invoice-4471.pdf", "terms.pdf"]
reader.mail.attachment(message.id, '1').bytes # the first one's content
```

### Read a forwarded mail

One that is attached to another as a whole.

```ruby
forward = reader.mail.attachment(message.id, '2')
if forward.content_type == 'message/rfc822'
  inside = ThunderbirdDesktop::ForwardedMail.parse(forward.bytes)
  puts inside.subject, inside.from, inside.to, inside.cc # nil for what it hasn't
  puts inside.body_parts.map(&:decoded) # each part plain text or HTML
  inside.attachments.map(&:name)                  # => ["terms.pdf"]
  reader.mail.attachment(message.id, '2.1').bytes # the first one's content
end
```

### Write a new mail

It opens in Thunderbird, for the user to review and send.

```ruby
drafts.mail(to: ['mira@lumo.example'], subject: 'Thursday', body: 'Does 10:00 work?')
```

### Reply to a mail

```ruby
reply = reader.mail.reply_to(message.id, all: true)
reply.to # => ["mira@lumo.example"], chosen by whoever sent the original: check it, or show it
reply.skipped # => [], addresses of the original that a draft can't take: tell the user
quote = ThunderbirdDesktop::ReplyDraft.quote(text: message.body, author: reply.author, date: message.date)
drafts.reply(reply, body: "It does.\n\n#{quote}")
drafts.reply(reply, body: 'Only to you.', cc: []) # to:, cc:, from: and subject: replace the reply's own
```

### Find somebody's address

In the address books, and among those the user has mail from or to. The start of each word is enough:
`mira kosk` and `mira@lum` find Mira Koskinen. Whom the user knows comes first.

```ruby
page = reader.contacts.search(query: 'mira', limit: 5)
page.hits.each { |person| puts "#{person.name} <#{person.address}>" }
page.hits.first.sources # => [:address_book, :mail], or one of them
page.unsearched.each { |place| puts "not searched: #{place.name}, #{place.reason}" } # an empty mail index, a damaged book
```

### Search the calendars

```ruby
today = Time.now
week = reader.calendar.search(after: today, before: today + (7 * 24 * 3600), limit: 20) # or query: 'standup'
week.hits.each { |event| puts "#{event.start.getlocal}  #{event.title}  (#{event.calendar})" } # those under way too
# The calendars that couldn't be searched, for the user to know; the reason is :not_stored or :switched_off.
week.unsearched_calendars.each { |calendar| puts "not searched: #{calendar.name}, #{calendar.reason}" }
reader.calendar.unsearched_calendars # the same without a search, for a check of the user's setup
reader.calendar.read(week.hits.first.id).attendees.map(&:email) # of a series, the occurrence found
```

### Create an event

It opens in Thunderbird's import window, for the user to add.

```ruby
drafts.event(title: 'Planning', start: Time.new(2026, 11, 26, 10), location: 'Room 2')
```

### When something fails

```ruby
begin
  reader.mail.search(query: 'invoice', limit: 5)
rescue ThunderbirdDesktop::Error => e
  warn e.message # for the user, e.g. that Thunderbird's search is off
end
reader.health # what there is to read: the mail index, how much is in it, whether the search is on
```

### Test your own program

Without a Thunderbird: a made-up profile, which the real reader opens, and drafts that open nothing.

```ruby
dir = Dir.mktmpdir # delete it after the test
profile = ThunderbirdDesktop::Testing::FakeProfile.create("#{dir}/profile") do |fake|
  fake.mail(from: 'Mira <mira@lumo.example>', subject: 'Invoice 4471', attachments: { 'invoice.pdf' => '%PDF-1.7' })
  fake.event(title: 'Standup', start: Time.new(2026, 11, 26, 10), repeats: 'FREQ=WEEKLY')
  fake.contact('Mira Koskinen', ['mira@lumo.example'], nickname: 'Grandma')
end
reader = ThunderbirdDesktop.open(profile:, cache_dir: "#{dir}/cache")

drafts = ThunderbirdDesktop::Testing::FakeDrafts.new
drafts.mail(to: ['mira@lumo.example'], subject: 'Paid') # what your program does
drafts.opened.last.to # => ["mira@lumo.example"]
```

### What is public

What this tour uses, the types it returns and the errors it raises. So are the builders that `Drafts` uses,
for a program that hands a draft over in its own way: `MailtoUri`, `ReplyDraft` and `IcsEvent`. The rest can
change in any release; most of it is marked `@api private`.

## What you need

- Linux, with Thunderbird from your distro, as a snap or as Flathub's Flatpak. With mail accounts in two of
  them, say which one to use: `Profile.discover(profile_dir: '…')`.
- For mail, and people in no address book: Thunderbird's search, *Settings → General → Turn on search across all
  email accounts*. It is on by default, but not in Fedora's package.
- For calendars: events kept on disk, so a local calendar, or a network one with *Offline Support* on. A search
  names the others, and those that Thunderbird itself switched off, after a failed login for example.
  One that you switched off isn't searched, nor named.

## Why is my mail not found?

- **It is in Trash or Junk.** Thunderbird leaves both out of its index. To include Trash: right-click the
  folder, *Properties*, *Include messages in this folder in Global Search results*. Leave Junk out: hostile
  mail collects there, and Thunderbird skips what is marked as spam anyway.
- **Only its headers are on this computer.** Then it is found by its subject and addresses, not its text.
  *Keep messages in all folders for this account on this computer*, in the account's *Synchronization &
  Storage*, changes that.
- **It is long.** Thunderbird indexes about the first 20,000 characters of each part.
- **The search was switched off for a while.** The index then stays as it was that day.

More, each fact with the version it was seen on: [`design/thunderbird.md`](design/thunderbird.md).

## Tested with

| Thunderbird | Package | What | Date |
|---|---|---|---|
| 162.0 | Fedora 45's | a first start: the launch, the profile, the search setting, an empty index; opening a mail, a reply and an event; mail from an IMAP account: search, read, an attachment | on every push |
| 153 ESR | Debian testing's | the same | on every push |
| 162.0 | Ubuntu's snap | the same, but for the mail from an IMAP account | on every push |
| 162.0, 153.9.0 ESR | Flathub's Flatpak | the same as Fedora's | on every push |

Two versions are tested: the latest and the latest ESR. Others, such as the 140 ESR in Debian 13, may work but aren't tested.
Calendars, a bigger mailbox and any mailbox on the snap were tested in pikuri by hand, 152 to 162.

## The text is as somebody wrote it

A subject, a name, a mail's body or an event's title is whatever its sender or organizer put there; the gem
cleans nothing out. Expect terminal escape sequences and other control characters, invisible characters,
right-to-left overrides and look-alike letters, and HTML in a forwarded mail's `body_parts`. Strip or escape
what matters where you show it: a terminal, a web page, a log.

## Developing

What to install, how to run the tests and how to release: [`CONTRIBUTING.md`](CONTRIBUTING.md).
