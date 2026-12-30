# thunderbird_desktop

Work with the Thunderbird on your computer from Ruby: search and read its mail, contacts and
calendars, and open a new mail, a reply or an event in it for you to review. It works through
Thunderbird's own files and command line. It never touches the network, never sends or imports
anything itself, and never changes Thunderbird's own data.

**Not released yet**, and its API still changes. It grew in
[pikuri](https://github.com/mvysny/pikuri), whose `pikuri-thunderbird` makes tools for an AI agent of
it; this gem knows nothing of LLMs. Where it is heading: [`design/ideas/`](design/ideas/).

## Try it

```ruby
gem 'thunderbird_desktop', git: 'https://github.com/mvysny/thunderbird_desktop.git', branch: 'master'
```

```ruby
require 'thunderbird_desktop'

profile = ThunderbirdDesktop::Profile.discover or abort 'no Thunderbird here'

reader = ThunderbirdDesktop.open(profile:, cache_dir: '~/.cache/my-app')
begin
  page = reader.mail.search(query: 'invoice', limit: 5)
  page.hits.each { |hit| puts "#{hit.date}  #{hit.from}  #{hit.subject}" }
  puts "The Trash of #{page.unsearched_trash.join(', ')} was not searched." if page.unsearched_trash.any?
rescue ThunderbirdDesktop::Error => e
  abort e.message # e.g. that its search is off
ensure
  reader.close # deletes its copy of the index
end

drafts = ThunderbirdDesktop::Drafts.new(profile:, outbox: 'my-app-outbox')
drafts.mail(to: ['a@example.com'], subject: 'Hi') # opens a window; sending is yours
```

## What you need

- Linux, with Thunderbird from your distro or as a snap. Its Flatpak isn't supported yet
  ([idea](design/ideas/flatpak.md)).
- For mail and contacts: Thunderbird's search, *Settings → General → Turn on search across all email
  accounts*. It is on by default, but not in Fedora's package.
- For calendars: events kept on disk, so a local calendar, or a network one with *Offline Support* on.

## Why is my mail not found?

- **It is in Trash or Junk.** Thunderbird leaves both out of its index. To include Trash: right-click the
  folder, *Properties*, *Include messages in this folder in Global Search results*. Leave Junk out: hostile
  mail collects there, and Thunderbird skips what is marked as spam anyway.
- **Only its headers are on this computer.** Then it is found by its subject and addresses, not its text.
  *Keep messages in all folders for this account on this computer*, in the account's *Synchronization &
  Storage*, changes that.
- **It is long.** Thunderbird indexes about the first 20 KB of each part.
- **The search was switched off for a while.** The index then stays as it was that day.

More, each fact with the version it was seen on: [`design/thunderbird.md`](design/thunderbird.md).

## Tested with

| Thunderbird | Package | What | Date |
|---|---|---|---|
| 162.0 | Fedora 45's | a first start: the launch, the profile, the search setting, an empty index; opening a mail, a reply and an event; mail from an IMAP account: search, read, an attachment | on every push |
| 153 ESR | Debian testing's | the same | on every push |
| 162.0 | Ubuntu's snap | the same, but for the mail from an IMAP account | on every push |
| 162.0, 153.9.0 ESR | Flathub's Flatpak, which the gem doesn't find or start by itself yet | the same as Fedora's | on every push |

Two versions are tested: the latest and the latest ESR. Others, such as the 140 ESR in Debian 13, may work but aren't tested.
Calendars, a bigger mailbox and any mailbox on the snap were tested in pikuri by hand, 152 to 162.

## What it returns is not safe

It is what the sender of a mail, or the organizer of an event, wrote: unsanitized, and possibly hostile.

## Developing

What to install, how to run the tests and how to release: [`CONTRIBUTING.md`](CONTRIBUTING.md).
