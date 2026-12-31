# Decisions

Why this gem is the way it is and not otherwise — FAQ-shaped: each entry is a question and its current
answer. Rewrite the answer when it changes; delete the entry when nobody asks any more. An entry is earned
by what it would cost to reverse, or by research the next person would otherwise redo. Not an entry: a name,
the testing library, the CI host, a version bump — a comment at the site of the choice, or nothing; nothing
about `design/` itself. What Thunderbird does is `thunderbird.md`'s, and an entry links there. Cite by slug,
`D_<slug>`, never by position; `grep '^## D_' design/decisions.md` is the index. An entry is as long as its
question needs: every road not taken keeps all of its losing reasons. When you have written an entry, re-read
it against the one above for consistency, and open the doc comments it touches and delete what they already
say.

---

## D_attachment_bytes — Why read an attachment from the offline mbox, found by its mail's Message-ID, rather than over IMAP or by Gloda's `messageKey`?

**Context.** Gloda has every message's decoded text and its attachment *list*, but never the bytes. Those are
only in Thunderbird's offline store, outside the databases that everything else is read from.

**Decision.** `prefs.js` and the mbox files are read too. {ThunderbirdDesktop::MessageStore} maps a Gloda
folder to its mbox through `prefs.js` and scans that for the `Message-ID:` header, and {ThunderbirdDesktop::MimeParts}
walks to Gloda's part number with the `mail` gem. The attachments are numbered as Gloda's `attachmentInfos` lists them, so to read a
message never touches the mbox. What is stored where: `thunderbird.md` § "Mail: mbox on disk".

**Alternatives rejected.**

- **Fetch the part over IMAP** — always complete, but this gem never touches the network. A message that isn't
  stored offline raises instead, for the caller to send the user to Thunderbird.
- **Seek by `messageKey`** — it is the IMAP UID under `ImapMail/`, not an offset. The offset is only in the
  `.msf` Mork summary, a format nobody should parse for one lookup, and the scan is fast enough: ~0.5 s over a
  440 MB `[Gmail]/All Mail`, so no offset memo either.
- **Number the attachments from a MIME walk** — the listing would then have to read the mbox too, and
  `c2attachmentNames`, Gloda's cheap list, omits forwarded mails. Nor is a walk needed: on a real profile
  all 1286 part numbers in `attachmentInfos` were there in the stored mails.
- **A MIME walker of our own** — ~20 lines matched every part, but a forwarded mail needs its headers decoded
  (RFC 2047), which the standard library can't do. Only the split at the boundaries is ours, as the `mail` gem
  leaves out most empty parts, and then a number opens another attachment.

## D_attachment_handle — Why is an attachment named by a path like `"2.1"`, rather than by a second number or its MIME part number?

**Context.** Gloda finds a mail by the names inside a mail forwarded in it, so a search for "CV" can land on a
forward whose CV was listed but couldn't be asked for. It needed a name for an attachment inside a forward,
and inside a forward of a forward.

**Decision.** {ThunderbirdDesktop::Mailbox#attachment} takes a string. `"2"` is the second of the message's
attachments, in Gloda's order; each further number is one of {ThunderbirdDesktop::ForwardedMail#attachments}
of the forward before it, to any depth. So that list must be the one Gloda shows for the same mail when it
isn't forwarded. The rule for that was measured, not ported, on mails of Apple Mail and Outlook and on odd
ones: `thunderbird.md`, "What `attachmentInfos` lists".

**Alternatives rejected.**

- **A second integer** stops one level down: a forward of a forward needs a third.
- **The MIME part numbers** (`1.2.2`) are unique at any depth, but don't follow the 1, 2, 3 of the list that
  the user sees.

## D_folder_names — Why does a mail folder go by its server path plus extra names, rather than by the name Thunderbird shows?

**Context.** A search compared the folder asked for with Gloda's own name for it. Gloda calls the `INBOX`
`Inbox`, or `Posteingang` in German, so a search in `INBOX` found nothing. Gloda's name is also out of date
after a rename or a change of language (`thunderbird.md`, `folderLocations`).

**Decision.** A folder is shown by its path on the server, which its URI gives and which is always current.
{ThunderbirdDesktop::MailFolder#named?} also takes the path's last part, the roles `inbox`, `sent` and `trash`,
and Gloda's name, so whatever a listing shows can be passed back.

**Alternatives rejected.**

- **Ignoring case alone** fixes `Inbox` but not `Posteingang`.
- **Gloda's name as the one shown** can be the old name of a renamed folder.
- **Paths and roles only**: a German user says "Posteingang", and is right to.

## D_recurrence_expansion — Why expand a recurring event with ice_cube on its wall clock, rather than with the `rrule` gem or our own expander?

**Context.** Thunderbird stores a series as one row dated at its first occurrence, plus its raw `RRULE`,
`EXDATE` and `RDATE` lines. A search by date that went by that row never found a weekly meeting begun in
January in this week: on a real profile every event it missed was a recurring one. The rule parts that profile
used: `UNTIL`, `BYDAY`, `INTERVAL`, `WKST`, `RDATE`, `COUNT`, `BYMONTHDAY`, `BYMONTH`, and 687 `TZID` params,
mostly on `EXDATE`.

**Decision.** {ThunderbirdDesktop::Recurrence} expands a series over the range searched, with ice_cube for the
`RRULE` alone and tzinfo for the event's zone, on the event's wall clock, so that DST can't move a 09:00
meeting. The rest of the lines, the parts of a rule that ice_cube ignores or reads otherwise than RFC 5545,
and the guards against a hostile rule are ours. A series that isn't expanded keeps its one stored row.

**Alternatives rejected.**

- **The `rrule` gem (Square)** — built for exactly this input (an RRULE string plus `tzid:`), but it requires
  ActiveSupport and its ten-odd dependencies, at a twentieth of ice_cube's downloads (4.8 M vs 94 M). ice_cube
  has no runtime dependency; its 0.17.0 gem was audited byte-identical to the `v0.17.0` tag, with no network,
  process, `eval` or file-writing code.
- **ice_cube's own `Schedule.from_ical`** splits `TZID` off and parses the time as the machine's zone, which
  misplaces every `EXDATE` of an event in another zone.
- **Expanding in the machine's zone, without tzinfo** — plain Ruby `Time` gives ice_cube only UTC, the machine
  zone or a fixed offset, so a New York series drifts an hour while the two zones' DST dates differ.
  ice_cube's fix for that is ActiveSupport too.
- **An expander of our own** — smaller to read when only the parts above were needed, but `BYDAY` ordinals,
  `WKST` with `INTERVAL` and month-end arithmetic are where expanders go wrong. Of what is ours, the zones and
  dates would be with any choice; `BYSETPOS` and the defaults that ice_cube gets wrong are its price.

## D_gloda_lock — Why does Gloda take a plain lock, rather than count its users or keep a registry?

**Context.** {ThunderbirdDesktop::Gloda#with_fresh_db} may close the connection, copy the database again and
rebuild the index, so another thread would hold a connection that is being closed. Sharing is worth having, and
not for safety alone: the copy of some hundred MB and the ~1 s rebuild are then paid once, and again whenever
Thunderbird writes, which it does on every read, star or tag.

**Decision.** One lock, around the block and around `#close`. Two agents, or two threads, share by being given
the same {ThunderbirdDesktop::Reader}.

**Alternatives rejected.**

- **A registry, `Gloda.for(path:)`, that counts its users** — the shape that "share the rebuild" suggests
  first. It hides a global between users who never meet, and it exists to count, which isn't needed: after a
  `#close` the next query opens the same copy again, so a co-owner pays a rebuild at most.
- **No lock, and a note that a reader is for one thread** — nothing here ran two at once. But the lock is a few
  lines, and without it whoever does would have to build a reader each, or redesign this one.

## D_contacts_order — Why does a contact search put whom the user knows first and report counts, rather than judge who is genuine or guess somebody's own name?

**Context.** Several people can match a name, and a namesake may have written more mails than the one who is meant.

**Decision.** {ThunderbirdDesktop::Contacts#search} puts first whom the user has in a book or wrote to. Each hit has its
`count`, `sent`, `name` and `sources`, facts from which a caller can judge.

**Alternatives rejected.**

- **Judge who is genuine**, and mark or drop the others — the index can't tell a stranger from a friend with a new
  address. What to make of a doubt differs too, between an address field and a mail filter, so it is the caller's.
- **Put whoever has the name as their own first**, taking the name in most of somebody's mails for it — tried, and wrong
  for people who use two. The user had written to `Mira <mk@x.example>` 3 times and she had signed as Mira Koskinen
  twice, but `mira koskinen` gave a stranger of that name with one mail before her. The guess was for a mailing list
  that has a poster's name, `Jon Snow via Dev`, and Gloda tells those lists: `thunderbird.md`, `mailing-list`.
