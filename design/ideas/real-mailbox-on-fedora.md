# Test against a real mailbox, natively on Fedora

`rake live` starts the installed Thunderbird once and reads its *empty* index. Mail, contacts, attachments
and calendars that a real Thunderbird wrote are covered only by pikuri's testbed
(`pikuri-thunderbird/dev/testbed/`, why: `pikuri:D_thunderbird_testbed`), by hand, on a dev VM, with
Ubuntu's snap. The specs here run on fixtures, which hold what we believe Thunderbird writes; the first
real profile proved them wrong four times (a literal `undefined` after an address, `Re:` dropped from
subjects, ghost rows, strangers counted as correspondents).

## What moves here

Its engine: the rootless dovecot, the IMAP sync, the indexer, the Marionette client, the session, the
`user.js` writer, the hand-off scripts (`js/`) and `compare-forwards`. For development only, in `dev/`, not
in the packaged gem. Its rule stays: we write what Thunderbird reads as input, and a real, headless
Thunderbird writes its own stores.

Alex's world stays in pikuri: `mail.yml` is written against `dev/demo-home`'s facts and the book's
transcripts. pikuri's `build` then runs this engine from a checkout beside its own.

## What changes on the way

- **A throwaway home**, as `rake live` has, instead of a VM with no Thunderbird data and a guard that
  refuses to run beside a real profile. `Launcher` already starts Thunderbird with the home it is given.
- **A small mailbox of our own**, one mail per fact in `design/thunderbird.md`, instead of a plot: the
  Outlook, Apple Mail and odd-leaf samples; a reply; a forward of a forward; a Gmail-like All Mail holding
  headers only; a mail in two folders; a dropped offline copy; a body over 20 KB; mail in Trash and in
  Junk; a second account on the same host; a one-off, an all-day and a recurring event with one occurrence
  moved.
- **Search switched on** in `user.js`, as Fedora ships it off.

Fedora 45 packages all of it (2026-12-30): Thunderbird 162.0, dovecot 2.4.5, whose config syntax the
engine already writes, and Xvfb.

## First step

`rake live` with one IMAP account and three mails: synced, indexed, found by `Gloda::Mail#search`, one
attachment read. Then the rest, a case at a time.

## Later cases

A localized Thunderbird; a folder renamed after it was indexed (from the source only, so far); Trash
included in the search; reading while a sync writes; an upgrade from the ESR to the latest on one profile;
a maildir store, which `MessageStore` refuses today.

## Open

- `Q_runtime`: the engine takes some 10 s for 200 mails on the VM. Is it still fast enough for every push
  once each packaging runs it?
- `Q_handoffs`: CI opens a mail, a reply and an event through `Launcher` and reads the windows back
  (`spec/live/drafts_spec.rb`). Do the `js/` hand-off scripts still add anything to that?
