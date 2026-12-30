# Test against a real mailbox, natively on Fedora

**Begun:** `rake live` has the installed Thunderbird download, index and serve a few mails,
Trash and Junk included, and the events of a local and two network calendars (`dev/testbed.rb`, `spec/live/mailbox_spec.rb`), in
about 5 s. No test covers the rest of what a real Thunderbird writes: most mail shapes, and
the contacts. pikuri's testbed had many of them, until it was dropped on 2026-12-30
(`pikuri:D_thunderbird_testbed`); its samples and scripts are in pikuri's git at `babeb47e`, in
`pikuri-thunderbird/dev/testbed/`. The specs on fixtures hold what we believe Thunderbird writes; the first real profile proved
them wrong four times (a literal `undefined` after an address, `Re:` dropped from subjects, ghost rows,
strangers counted as correspondents).

## Next, a case at a time

Each is a mail in `spec/live/mail/` or an option of `Testbed`, and one `it`:

1. **A bug the network calendar found: a series in a Windows time zone isn't expanded.** Outlook's feeds name
   theirs `Central Europe Standard Time`, which `Recurrence#zone` doesn't know, so a search finds a weekly
   meeting only at its first date, and only the log says so. It needs a table from Windows names to Olson's, as
   Unicode CLDR's `windowsZones.xml`. To test, give `spec/live/calendars/work.ics`'s "Budget review" an `RRULE`.
2. **The contacts.** `Contacts` reads the index's own author and recipient columns, so they need no address
   book, only mail: a Sent folder (`special_use`), whose people rank first and make `domains_sent_to`; a
   stranger who writes under a friend's name; a name with a comma, and an address without a name.
3. **The rest of the mail**, one per fact in `design/thunderbird.md`: the Outlook, Apple Mail and odd-leaf
   samples, with `compare-forwards`; a forward of a forward; a Gmail-like All Mail holding headers only; a
   mail in two folders; a dropped offline copy; a body over 20 KB; a second account on the same host.
4. **The hand-offs to a running Thunderbird** (`spec/live/drafts_spec.rb` has the ones that start it), through
   the real `Launcher`, the compose window read back with pikuri's `js/` scripts.
   A probe did it in 0.4 s. It needs `Xvfb` and a D-Bus session (`dbus-run-session`): without the bus a
   second Thunderbird starts and no window opens. Headless, only Thunderbird's own handler works. CI has to
   install both.

## Known from pikuri's testbed

Thunderbird 159 and 160 on Ubuntu's snap, 2026-11.

- **Mail in Local Folders isn't indexed on its own.** An mbox put there gets no `.msf`, and Gloda skips it.
  `getDatabaseWithReparse` on each folder first, which throws `NS_ERROR_NOT_INITIALIZED` to say that the
  reparse has begun; then `GlodaMsgIndexer.indexFolder`, which alone indexes nothing.
- **To drop a mail's offline copy**, `folder.msgStore.deleteMessages` after the index: it sets the expunged bit
  in the mbox's `X-Mozilla-Status`, and Gloda, which listens to folders, keeps the row and its text.
- **A second account on the same host** gets the folder `127.0.0-1.1`, but only if the first one's exists
  already; on a new profile both get `127.0.0.1`. So create that one, empty.
- **The snap on Xvfb needs `DISABLE_WAYLAND=1`** where a desktop session runs, for the launch of a draft too:
  its launcher picks Wayland by the session's socket, whatever `DISPLAY` says, and Thunderbird exits with
  "cannot open display".
- **Dovecot can't stand in for Gmail's `X-GM-EXT-1`**, so Thunderbird's Gmail-only paths, as one offline body
  for all labels, stay untested: told of the capability, Thunderbird asks for `X-GM-MSGID`, and gets a BAD.
- **That a start stays off the network** is checked with Mozilla's log, `MOZ_LOG_FILE=…` and
  `MOZ_LOG="nsHostResolver:5,nsSocketTransport:5,nsHttp:3"`: no DNS lookup, no HTTP channel, only loopback.
  To repeat after an upgrade, as `user.js` holds the list of what to switch off.

## Later cases

A localized Thunderbird; a folder renamed after it was indexed (from the source only, so far); a mail marked
as junk after it was indexed, which stayed in the index when tried, against the source; reading while a sync
writes; an upgrade from the ESR to the latest on one profile; a maildir store, which `MessageStore` refuses
today; this mailbox on the snap, which sees neither our `/tmp` nor a home we give it.

No Containerfile: CI's Fedora and Debian jobs are containers already.
