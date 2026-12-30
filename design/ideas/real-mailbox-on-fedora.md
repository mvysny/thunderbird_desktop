# Test against a real mailbox, natively on Fedora

**Begun:** `rake live` has the installed Thunderbird download, index and serve three mails
(`dev/testbed.rb`, `spec/live/mailbox_spec.rb`), in about 5 s. The rest of what a real Thunderbird writes,
most mail shapes and the calendars, is still covered only by pikuri's testbed
(`pikuri-thunderbird/dev/testbed/`, why: `pikuri:D_thunderbird_testbed`), by hand, on a dev VM, with
Ubuntu's snap. The specs on fixtures hold what we believe Thunderbird writes; the first real profile proved
them wrong four times (a literal `undefined` after an address, `Re:` dropped from subjects, ghost rows,
strangers counted as correspondents).

## Next, a case at a time

Each is a mail in `spec/live/mail/` or an option of `Testbed`, and one `it`:

1. **Mail in Trash and in Junk.** The server marks the folders `\Trash` and `\Junk`. Neither is indexed, so
   neither is waited for; then Trash included in the search.
2. **A local calendar** in `local.sqlite`, with a one-off, an all-day and a recurring event with one
   occurrence moved, added over Marionette; then a cached network one, as pikuri's.
3. **The rest of the mail**, one per fact in `design/thunderbird.md`: the Outlook, Apple Mail and odd-leaf
   samples, with `compare-forwards`; a forward of a forward; a Gmail-like All Mail holding headers only; a
   mail in two folders; a dropped offline copy; a body over 20 KB; a second account on the same host.
4. **The hand-offs to a running Thunderbird** (`spec/live/drafts_spec.rb` has the ones that start it), through
   the real `Launcher`, the compose window read back with pikuri's `js/` scripts.
   A probe did it in 0.4 s. It needs `Xvfb` and a D-Bus session (`dbus-run-session`): without the bus a
   second Thunderbird starts and no window opens. Headless, only Thunderbird's own handler works. CI has to
   install both.

## Then pikuri

Alex's world stays there: `mail.yml` is written against `dev/demo-home`'s facts and the book's transcripts.
Its `build` then runs this engine. Its Gemfile takes this gem from git, so `dev/` comes along, until it takes a
released gem, which has no `dev/`.

## Later cases

A localized Thunderbird; a folder renamed after it was indexed (from the source only, so far); a mail marked
as junk after it was indexed, which stayed in the index when tried, against the source; reading while a sync
writes; an upgrade from the ESR to the latest on one profile; a maildir store, which `MessageStore` refuses
today; this mailbox on the snap, which sees neither our `/tmp` nor a home we give it.

No Containerfile: CI's Fedora job is a container already. `version-matrix.md` may want one, for Debian.
