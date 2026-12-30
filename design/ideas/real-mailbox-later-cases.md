# More cases for the live specs: a running Thunderbird, and mailboxes that need more of `Testbed`

**Delayed to 2026-12-31**, after [`real-mailbox-on-fedora.md`](real-mailbox-on-fedora.md), which has the
cases to do first. None of these is a known bug of the gem. "pikuri's" scripts are in pikuri's git at `babeb47e`,
in `pikuri-thunderbird/dev/testbed/`.

## Next, a case at a time

1. **The hand-offs to a running Thunderbird** (`spec/live/drafts_spec.rb` has the ones that start it), through
   the real `Launcher`, the compose window read back with pikuri's `js/` scripts. First, as a user's Thunderbird
   mostly runs already, and this was only tested by hand.
   A probe did it in 0.4 s. It needs `Xvfb` and a D-Bus session (`dbus-run-session`): without the bus a
   second Thunderbird starts and no window opens. Headless, only Thunderbird's own handler works. CI has to
   install both.
2. **The mailboxes that need a new option of `Testbed`**, one `it` each: a Gmail-like All Mail holding headers
   only; a dropped offline copy; a second account on the same host.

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
