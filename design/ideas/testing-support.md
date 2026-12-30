# Test support for programs that use this gem

A program that uses this gem has to test itself without a Thunderbird. Today it would write SQLite tables by
hand, as our own specs and pikuri's do.

## Proposal: fake the profile, not the reader

`require 'thunderbird_desktop/testing'` gives a `FakeProfile`, which writes a small profile that the real
`Reader` opens:

```ruby
profile = ThunderbirdDesktop::Testing::FakeProfile.create(dir) do |p|
  p.mail(from: 'Mira <mira@lumo.example>', subject: 'Invoice 4471', body: '…')
  p.event(title: 'Standup', start: Time.new(2026, 11, 26, 10))
end
reader = ThunderbirdDesktop.open(profile:, cache_dir:)
```

A dummy `Reader` instead would need a search, a ranking, folders, recurrences and errors of its own, and tests
would pass against what the real one doesn't do. This way an `EmptyIndex` or a `NotDownloaded` is the real one.
It needs no Thunderbird, only SQLite and files; `spec/thunderbird_desktop/reader_spec.rb` does it by hand.

`Drafts` is different: three methods that return nothing. A `FakeDrafts` keeps what it was called with, for the
test to look at, and still runs the real builders, so that a bad argument fails there too.

## What it writes

- `global-messages-db.sqlite`: folders, messages, their text and `attachmentInfos`.
- An mbox per folder, for attachments and replies, and `prefs.js`, for the accounts and identities.
- `calendar-data/local.sqlite`.

## Steps

1. `FakeProfile` with mail in one account's Inbox, then folders, attachments, a headers-only mail, events.
2. Our own specs on it: seven files `CREATE TABLE` by hand. What tests a broken or odd row keeps its SQL.
3. `FakeDrafts`, and a section in the README.
4. pikuri's tool specs, the first user outside.

## Open questions

- `Q_schema_drift`: what keeps its tables like Thunderbird's? Lean: a live spec compares the tables and columns
  it creates with those of the profile a real Thunderbird made.
- `Q_mail_input`: fields, or a whole `.eml`? Lean: fields, and `eml:` for a mail with attachments; then the body
  Gloda would extract has to be derived, or given.
- `Q_loading`: Zeitwerk eager-loads `lib/`, so `testing/` has to be ignored there and required by hand, or a
  program loads it in production.
- `Q_before_release`: in 0.1.0 or after it? Lean: before, as pikuri's move to this gem is its first use. Nothing
  in the API depends on it, though.
