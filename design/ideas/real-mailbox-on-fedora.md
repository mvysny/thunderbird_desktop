# Test against a real mailbox, natively on Fedora

**Begun:** `rake live` has the installed Thunderbird download, index and serve a few mails,
Trash and Junk included, the events of a local and two network calendars, and the contacts
(`dev/testbed.rb`, `spec/live/mailbox_spec.rb`), in about 5 s. No test covers the rest of what a real
Thunderbird writes: most mail shapes. pikuri's testbed had many of them, until it was dropped on 2026-12-30
(`pikuri:D_thunderbird_testbed`); its samples and scripts are in pikuri's git at `babeb47e`, in
`pikuri-thunderbird/dev/testbed/`. The specs on fixtures hold what we believe Thunderbird writes; the first real profile proved
them wrong four times (a literal `undefined` after an address, `Re:` dropped from subjects, ghost rows,
strangers counted as correspondents).

This file is the work for 2026-12-30: what gives a wrong answer, and the mails that need nothing new in
`Testbed`. The rest is in [`real-mailbox-later-cases.md`](real-mailbox-later-cases.md).

## Next, a case at a time

1. **People who are in the address book.** Gloda adds their names to `c4recipients` after the last address
   (`GlodaFundAttr.sys.mjs`, not tried on a real Thunderbird). On a made-up profile with the cell
   `Mira Koskinen <mira@lumo.example>, tomas@garden.example Mira Koskinen undefined`, a contact search for "mira"
   also finds `tomas@garden.example`, named Mira Koskinen: the wrong person's address. `Hit#to` shows the name
   after Tomas too. It takes a last recipient without a name, and somebody on the mail with a card.
   First a live spec, with a card in the testbed's address book. Lean for the fix: ignore what follows the last
   address in `c4recipients`.
2. **The mails that are only a file** in `spec/live/mail/` and an `it`, one per fact in `design/thunderbird.md`:
   - the Outlook, Apple Mail and odd-leaf samples, with `compare-forwards`. First of these, as the numbering of
     attachments was measured on 159 alone, and a wrong number opens another attachment;
   - a forward of a forward;
   - a body over 20 KB;
   - a mail in two folders.
