# What Thunderbird does on disk, and what it takes on its command line

Facts about Thunderbird, not about this gem, each with the version and date it was seen on. They took a
real, populated Thunderbird to find, and span several classes; why one class is shaped as it is, is in
its doc comment. "Testbed" is a demo profile that a real Thunderbird built, by scripts that
[pikuri](https://github.com/mvysny/pikuri) dropped on 2026-12-30: they are in its git at `babeb47e`, in
`pikuri-thunderbird/dev/testbed/`, as are the `dev/` paths below, except `dev/testbed/js/sync.js`, which is here.
A `pikuri:D_…` is an entry of its `design/decisions.md`.

A new fact goes here with its version, its package and its date.

Caveat: most of this was probed on one real install (Thunderbird 152.0, 2026-07;
snap; Gmail + iCloud IMAP; CalDAV calendars); the attachment facts were re-probed on it at Thunderbird 157
(2026-10), against the Gmail account. The specs run against synthetic fixtures
built to this schema; the testbed adds a profile a real Thunderbird
159 built, with an IMAP account synced from a local dovecot — generic IMAP,
not Gmail's labels-as-folders, and with every body offline, so on-demand IMAP
attachments are still checked only on that one install.

## Profile & install roots

- `profiles.ini` is a small INI: a `[ProfileN]` section per profile (`Path`,
  relative when `IsRelative=1`) and, on some installs, an `[Install<hash>]`
  section per Thunderbird installation, whose `Default=` repeats the `Path` of
  the profile that installation uses. The snap probed above has none, and
  there `Default=1` marks the active profile. **Where `[Install…]` exists,
  `Default=1` misleads:** a first start of Fedora 45's 162.0 creates two
  profiles, uses `default-release`, names it in `[Install…]`, and marks the
  other, empty one `Default=1`.
- What 162.0 does with an ini it didn't write (2026-12-29, headless, scratch
  homes): with no `[Install…]`, it adopts the `Default=1` profile if that was
  ever used, and otherwise creates a new one; with an `[Install…]` naming an
  unlisted profile it opens none, so discovery raises there too. An absolute
  profile's `[Install…]` `Default=` is the absolute path.
- Roots: **snap** `~/snap/thunderbird/common/.thunderbird/`, **snap_xdg**
  `~/snap/thunderbird/current/.config/thunderbird/`, **apt** (any
  distro's package) `~/.thunderbird/`, **xdg** `$XDG_CONFIG_HOME/thunderbird/`.
  **flatpak**, **flatpak_esr** and **flatpak_old**: the next entries.
- **Flathub's Flatpak keeps its profile in `~/.var/app/<id>/.thunderbird/`**, both the 162.0
  (`org.mozilla.thunderbird`) and the 153.9.0 ESR (`org.mozilla.thunderbird_esr`): the app asks Flatpak to
  keep its `~/.thunderbird` there (`persistent=.thunderbird`), and that folder, existing from the start, wins
  over the xdg root here too. `profiles.ini` has an `[Install…]` section, and the profile in use is
  `default-release`, in the ESR `default-esr`. Unlike the snap, Flatpak follows the caller's `HOME`; an app
  installed with `--user` is then found only with `FLATPAK_USER_DIR` set (first starts, headless, Flatpak
  1.16.6 on Ubuntu 26.04, 2026-12-30).
- **Flathub renamed the ESR:** `org.mozilla.Thunderbird` (140.10.2 ESR, end of life) is replaced by
  `org.mozilla.thunderbird_esr` (Flathub's API, 2026-12-30). On the new app's first run Flatpak renames
  `~/.var/app/<old id>` to the new id and links the old name to it, unless the new folder exists already
  (`previous_ids` in Flatpak's `common/flatpak-run.c`, read, not tried). So both roots are one directory, and
  between the update and that run only the old one exists, whose app is gone.
- **`~/.thunderbird` wins whenever it exists**, even empty, even beside a
  profile already in the xdg root; only without it does 162.0 use the xdg root.
  It follows an absolute `XDG_CONFIG_HOME` and takes `~/.config` for a relative
  one.
- **The snap moved its root likewise** (2026-12-30, Ubuntu 26.04, first starts):
  153.9.0 ESR creates the snap root; 162.0 and 163.0b4 the snap_xdg one, unless
  the snap root exists, even empty, which then wins. So a snap updated since
  before the move keeps the old root.
- **The snap_xdg root is a folder of the snap's revision**,
  `~/snap/thunderbird/1359/.config/thunderbird/`. An update copies the profile
  into the new revision's folder and leaves the older copy, which goes stale;
  the link `~/snap/thunderbird/current` names the revision last *started*, so it
  still points at the live profile between an update and the next start (162.0 to
  163.0b4).
- **snapd ignores the caller's `HOME`** and `XDG_CONFIG_HOME`: it takes the home from the user
  database and sets both to the snap's own folders (`SNAP_REAL_HOME` has the
  real one). A snap can't be pointed at a throwaway home.
- In a host's own Flatpak `XDG_CONFIG_HOME` is the app's folder, but
  `--filesystem=xdg-config/thunderbird:ro` mounts the user's folder there as
  well as at its real path (Flatpak 1.18.6), so discovery needs no special case.
- `.parentlock` at the profile root is Thunderbird's running-instance lock — a
  cheap "is TB open?" probe. The `lock` symlink beside it (`lock ->
  <ip>:+<pid>`) **outlives a clean exit**, so its presence proves nothing.
- `thunderbird -profile <dir>` runs on any directory and neither creates nor
  touches `profiles.ini`.
- **`thunderbird -profile <dir> mailto:…` always opens the draft in that profile**, whatever is running: a
  Thunderbird on it, started plainly, with `-P <name>` or with `-profile`, gets the draft, also when `<dir>`
  goes through a symlink; beside one on another profile, a second starts. Without `-profile` it goes to the
  default profile, even while only another one runs (162.0-1.fc45, two profiles, Xvfb and a D-Bus session,
  2026-12-30). So {ThunderbirdDesktop::Launcher} names a profile the caller picked.
- **To a Flatpak, `-profile` must name the folder as the sandbox sees it**, `~/.thunderbird/<name>`. Given
  `~/.var/app/<id>/.thunderbird/<name>`, the same folder, a Thunderbird already running on it isn't reached and
  no draft opens: its D-Bus name is made from the path. Without `-profile` the running one gets the draft
  (162.0 and 153.9.0, Xvfb and a D-Bus session, 2026-12-30).
- **The snap launcher links its root to an existing `~/.thunderbird`.** Started
  while `~/.thunderbird` existed and the snap root didn't, snap 159 created
  `~/snap/thunderbird/common/.thunderbird -> ~/.thunderbird`. For a user
  migrated from the deb, both roots are then one directory, so discovery
  compares roots by realpath.

## Mail: the Gloda index (`global-messages-db.sqlite`) — the mail source

A complete, pre-decoded search index, kept current only while Thunderbird's
*Turn on search across all email accounts* setting (*Enable Global Search and
Indexer* before) is on. **Fedora's package has it off by default** (`all-redhat.js`;
Mozilla's build has it on), and `prefs.js` names only what differs from the default:
on Fedora it says `true` or nothing (162.0-1.fc45, scratch profiles, 2026-12-30). Debian's
package leaves it on (153.7.0esr-2, a first start, 2026-12-30). On Fedora, never
switched on, Thunderbird still creates the file, 1.2 MB with no message in it; **switched
on and off again, `prefs.js` is silent and the index full but frozen**, so neither tells. The
default does: the profile's `compatibility.ini` names the program's folder
(`LastPlatformDir=/usr/lib64/thunderbird`), whose `defaults/pref/*.js` holds what a distro
changed. Fedora's build then loads `/etc/thunderbird/pref/*.js` and, last,
`/etc/thunderbird/defaults/pref/*.js` (marker files read back over Marionette, 162.0-1.fc45,
2026-12-30), each folder in reverse alphabetical order (`pref_LoadPrefsInDir` in Mozilla's
`Preferences.cpp`). A sandboxed host can't read the program's
folder, and there a silent `prefs.js` leaves the setting unknown. In Thunderbird's own Flatpak
`LastPlatformDir` is `/app/lib/thunderbird`, a path inside the sandbox; the host has `/app` at
`app/<id>/current/active/files` in `~/.local/share/flatpak` or `/var/lib/flatpak`. That folder changes no
default, so its search is on (162.0 and 153.9.0, 2026-12-30). In Mozilla's build, switching it off writes
`user_pref("mailnews.database.global.indexer.enabled", false);` to `prefs.js`
and stops the indexer, and **the file stays, frozen**: Gloda deletes it only
when it's corrupt or its schema changes (testbed, Thunderbird 160, 2026-11-21).
So search only when the file exists *and* the setting isn't known to be off
({ThunderbirdDesktop::Profile#gloda_setting}). Tables that matter:

- **`messagesText`** — an FTS3 virtual table over `body`, `subject`,
  `attachmentNames`, `author`, `recipients` (already MIME-decoded,
  HTML-stripped, attachment *names* extracted). Its backing store is the plain
  table **`messagesText_content(docid, c0body, c1subject, c2attachmentNames,
  c3author, c4recipients)`**.
- **`messages`** — `id` (= FTS `docid`), `folderID`, `messageKey`,
  `conversationID`, `date` (**PRTime = µs since epoch**, ÷1e6 for Unix
  seconds, second granularity), `headerMessageID` (the RFC822 `Message-ID`),
  **`deleted`**, `jsonAttributes`, `notability`.
- **`folderLocations`** — `id`, `folderURI`, `dirtyStatus`, `name`,
  **`indexingPriority`**: `-1` = never indexed (Gloda's sentinel), else `20`
  (normal) / `50` (INBOX) / `60` (Sent). Resolves a hit's `folderID` → folder.
  Trash and Junk default to `-1`, but the folder's Properties → "Include
  messages in this folder in Global Search results" sets them to `20`, and
  Gloda then indexes what is already there (testbed, Thunderbird 162,
  2026-12-22: a mail moved to the local Trash was found within 10 s, and read
  in full; an IMAP Trash without its Offline flag was indexed from headers
  alone). {ThunderbirdDesktop::UnsearchedTrash} finds the Trash folders
  still at `-1`, matching Gloda's row to the
  account's `trash_folder_name` in `prefs.js`. Thunderbird writes that itself, for the folder the IMAP server
  marks `\Trash`, and in Unicode: `Kôš`, where the folder's URI has IMAP's `K&APQBYQ-`; a nested one is
  `[Gmail]/Bin` (162.0-1.fc45, dovecot, 2026-12-30). ESR 153.7.0 (Debian testing) leaves the pref unset at the
  first folder discovery, so nothing tells that `Kôš` is the Trash, and at the second writes it in IMAP's
  encoding, `K&APQBYQ-`; 153.9.0 (Debian sid) writes `Kôš` at the first (testbed, 2026-12-30; 153.8 not
  tried). In such a folder Gloda still skips a message whose `junkscore`
  is 100, so including a spam folder finds little, and it is where hostile mail collects. Nothing in
  `folderLocations` says which folder that is (`getDefaultIndexingPriority` goes by a folder flag).
- **Two rows with one `folderURI`: the newer one counts.** A rename can leave them, and Thunderbird
  loads the rows by id, the last winning (`_getAllFolderMappings`), so only that row's
  `indexingPriority` follows the user's setting. Until the restart after the rename it can be the older
  one (`renameFolder`), which the index can't tell. From the source of 162, not tried.
- **A Sent folder out of the index is at `-1` like any other**, not `60`; an identity's `fcc_folder` in
  `prefs.js` still names it ({ThunderbirdDesktop::Accounts#sent?}).
- **Never trust `folderLocations.name`.** It is the folder's `localizedName` on the day it was first
  indexed (`_mapFolder`, `GlodaDatastore.sys.mjs`), and no statement ever updates it. Seen on
  Thunderbird 162.0-1.fc45 in German, syncing two accounts from a local dovecot (2026-12-30):
  `…/INBOX` is `Posteingang`, and still is after switching to English; a folder renamed from
  `Projects` to `Clients` keeps its old mail under the old name, beside a second row with the new
  one and the same URI; `Sent`, which the window calls `Gesendet`, is `Sent`, and `ÚČty` is the raw
  `&ANoBDA-ty`, both probably indexed before Thunderbird had worked out their names. `folderURI` was right
  every time, and `indexingPriority` 60 marked the Sent folder under both its English and its German
  server name. So {ThunderbirdDesktop::MailFolder} names a folder by its URI, where an IMAP inbox
  is `INBOX` in any language, and takes Gloda's name only as one more it answers to.
- **`contacts` / `identities` / `contactAttributes`** — the email↔name
  correspondence graph. `contacts` is **dead for resolution** — `frecency` /
  `popularity` are 0 for every row and `name` is unreliable (often a bare
  address or junk), so {ThunderbirdDesktop::Contacts#search} reads the
  *decoded* `c3author` / `c4recipients` columns too (name + address
  together, as each mail wrote them), and goes by the names here only for those in `Cc` and `Bcc` (below).
  `identities(kind, value)` alone tells little: it holds **every author**, so a domain that only ever wrote *to*
  the user is there too, and anybody can write to them. {Contacts#domains_sent_to} reads the recipients of
  Sent-folder messages instead (it misses an unencoded `bücher.example`, garbled there; `xn--…` is fine).
- **A literal `undefined` in the author/recipient text.** Gloda writes
  `Mira Koskinen <mira@lumo-studio.example> undefined` into
  `c3author` / `c4recipients`. It stands for the address-book name of a person without one, and Gloda
  appends these at the end, one per person, `Cc` and `Bcc` included, not after each address:
  `Mira <…>, Jana <…> undefined undefined`. The owner as author gets none, as a recipient one
  (`GlodaFundAttr.sys.mjs`, and seen on 162.0-1.fc45, 2026-12-30).
- **A person with a card has its display name there instead**, whatever the mail calls them:
  `juha.salo@inbox.example Juha Salo` as author, and as recipients
  `Mira <…>, tomas@garden.example Mira Koskinen undefined undefined noor@haddad.example`, where Mira's name seems to
  be Tomas's, and the last is no recipient but what a `Bcc` person's card has for a name. An empty name leaves
  only the space. A mail to nobody but a `Bcc` has them too, after its `undisclosed-recipients: ;`, or after nothing
  but the space if it has no `To`. The card is looked up while the mail is indexed (testbed, the same on 162.0-1.fc45 and
  ESR 153.7.0, 2026-12-30). So {ThunderbirdDesktop::Gloda.strip_undefined} keeps an author's, and
  {ThunderbirdDesktop::Gloda::People#to_header} drops all of the recipients'.
- **`messages.jsonAttributes` tells who is in which header**, by `identities.id`: `from` (one author, if there are
  several), `to`, `cc` and `bcc`, and `recipients`, which has everybody of the last three but the author, once each,
  in the order of the names at the end of `c4recipients`. Each stands under the id its name has in
  `attributeDefinitions`. A list has the people Gloda knew already first, not the header's order. `c4recipients`
  has the `To` header only. Of all these, `messageAttributes` has only `involves`, a row per person, the author
  included, whatever the header (`spec/live/people_spec.rb`, 162.0-1.fc45 and Debian's 153.7.0 ESR alike,
  2026-12-30). {ThunderbirdDesktop::Gloda::People} reads them, and {ThunderbirdDesktop::Gloda} has a view of whom
  a mail went to, `recipients`.
- **`contacts.name` is the card's name, for a recipient too**, if the card was there before Gloda first saw the
  address, and follows a later edit of the card, while `c4recipients` keeps the old name. **A mail that the user then
  sends them can bring the old name back** (seen each time in one session, both versions). A card added later
  changes nothing until it is edited, but the columns of the mails that follow have its name. Without a card it is
  the name in the first mail with the address, whoever wrote that mail, or else the address. A mailing list that rewrites
  `From` is called after its first poster, `Jon Snow via Dev`, while `To` has its own name (same spec, both versions).
- **`mailing-list` is the list a mail came through**, the `identities.id` of the address in its `List-Post: <mailto:…>`.
  `messageAttributes` has a row for it, and `jsonAttributes` a list, but no key if the mail has none. So a mail whose
  `from` is also its `mailing-list` has a poster's name in `From`, `Jon Snow via Dev <dev@lists.example>`:
  {ThunderbirdDesktop::Gloda}'s view `list_posts`. `<https://…>, <mailto:…>` gives the address too. A `List-Id` alone,
  `List-Post: NO` and `<MAILTO:…>` give none, and `<mailto:dev@lists.example?subject=x>` an address with the `?subject=x`
  in it. **A mail with only its headers has none**, whatever its `List-Post` (testbed, 162.0-1.fc45 and Debian's 153.7.0
  ESR alike, 2026-12-31): the header is read only from the whole mail, by `/<mailto:([^<>]+)>/` (162's source, only read).
- **A reply can give a list its poster's name in `To`**, which {ThunderbirdDesktop::Contacts} knows by its ` via `. What
  the compose window has for a mail `From: Jon Snow via Dev <dev@lists.example>`, `To: Dev <dev@lists.example>`, with a
  `List-Post`, by its `Reply-To` (same versions and day):

  | `Reply-To` | Reply | Reply All | Reply List |
  |---|---|---|---|
  | none | `Jon Snow via Dev <dev@…>` | `Jon Snow via Dev <dev@…>` | `dev@…` |
  | Jon | `Jon Snow <jon@…>` | Jon, `Dev <dev@…>` | `dev@…` |
  | the list | `Jon Snow via Dev <dev@…>` | `Dev <dev@…>` | `dev@…` |
  | the list, Jon | `Jon Snow via Dev <dev@…>` | `Dev <dev@…>`, Jon | `dev@…` |
- **A mail can have the old names of a deleted one.** For a mail with the `Message-ID` of one that was just deleted,
  Gloda takes over that row: `jsonAttributes` and the body are the new mail's, `c3author` and `c4recipients` stay the
  old one's (`GlodaDatastore.sys.mjs`; seen when a mail in Drafts was replaced by one in Sent with other recipients,
  162.0-1.fc45 and Debian's 153.7.0 ESR, 2026-12-31). Thunderbird's own drafts get a new `Message-ID` each time they are
  saved or sent (162.0-1.fc45), so it takes another program that keeps it. If the text ends in as
  many `undefined` as the new mail has recipients, only those come off: of `xen@x.example undefined Tomas Berg undefined`,
  `to` keeps Tomas's name, and Xen is found by it.
- **Odd headers leave odd people.** `To: Recipients` gives the address `Recipients`, `Bob bob@x.example` gives
  `"bob bob"@x.example`, and an unencoded `jörg@bücher.example` has U+FFFD for its `ö` and `ü`. An empty group gives
  nobody, and `<mailto:bob@x.example>` gives `bob@x.example` (same spec, both versions). Letters beyond Latin-1 become
  others: `jaša@odd.example` is `jaaa@odd.example` there, `łukasz@…` is `bukasz@…` (162.0-1.fc45 and Debian's 153.7.0
  ESR, 2026-12-31). So the contact search may not find such a person, or give the wrong address.
- **A comma inside a name isn't always quoted there.** `"Koskinen, Mira" <…>` keeps its quotes, but the same
  name sent as an encoded word (`=?UTF-8?Q?Koskinen=2C_Mira?=`) is stored as `Koskinen, Mira <…>`, so the
  columns can't be split at commas alone (162.0-1.fc45, over IMAP, 2026-12-30).
- **Gloda keeps about 20,000 characters of each body part.** It indexes with
  `saneBodySize` (`MAX_SANE_BODY_PART_SIZE = 20 * 1024`, `MimeMessageEmitter.sys.mjs`) and takes
  no more once a part is that long, so a plain text ends with the line that got it there. The newlines at the end
  count but aren't kept: of 150 texts in paragraphs, 7 were cut and yet 1 or 2 characters short of the cap, and more empty
  lines at that place leave it shorter still. The source's comment
  says bytes, but it counts a JavaScript string's length: a text of 21 KB is kept whole when its letters take
  two bytes and so it has fewer characters; an emoji counts as two. An HTML part is cut
  before its markup is stripped, so less of its text is left
  (162.0-1.fc45 and Debian's 153.7.0 ESR, 2026-12-30). The cap is
  {ThunderbirdDesktop::Gloda::PART_CAP}, which {ThunderbirdDesktop::Mailbox::Message#cut?} goes by.
- **The FTS subject drops `Re:`** — a reply's `c1subject` is the bare subject,
  so a search by subject can't tell a thread's replies from its opener.
- A `messages` row with a null `folderID` is a **ghost**: Gloda's placeholder
  for a message a thread references but the store doesn't hold. Counting real
  messages means `WHERE folderID IS NOT NULL`.
- **`attributeDefinitions` / `messageAttributes`** — extensible per-message
  attributes; ids seen: 57 `tag`, 58 `star`, 59 `read`, 60 `repliedTo`,
  61 `forwarded`. (Relevant to churn — see the change counter below.) Ids are
  assigned per profile, so code looks one up by `name`.
- **`attachmentInfos`** (id 51 there) — the attachment list, stored in
  `messages.jsonAttributes` under the attribute's id as **positional arrays**
  `[name, contentType, size, part, externalUrl, isExternal]`. Verified over
  all 1286 attachments of the IMAP account: every `part` resolved to the right
  leaf of the stored message (root `1`, children `1.1`, `1.2`, …); `contentType`
  beats the part's own header (7 parts said `application/octet-stream` where
  Gloda, going by the file name, said `text/csv` etc.); `size` is the decoded
  size for every binary part, but `-1` when unknown, a few percent off for
  text, and noise for a `message/rfc822`: `0` for every one on the Gmail
  account, an unrelated non-zero number on the testbed's dovecot account (526
  to 6941, Thunderbird 159; for several forwards 162.0 and 153.7.0 gave different ones). `isExternal` marks a part
  whose bytes are at a remote URL — never set on IMAP, and **not** the flag
  for a detached attachment (that is a `text/x-moz-deleted` part). The FTS
  column `c2attachmentNames` **omits forwarded mails**, so a
  listing should number this list instead — yet it *carries* the names of the
  attachments inside a forward, at any depth, which this list omits
  (159; a forward of a forward on 162.0-1.fc45 and Debian's 153.7.0 ESR, 2026-12-30),
  so a search can find a mail by an attachment name its listing
  never shows. {ThunderbirdDesktop::ForwardedMail}
  lists it.
- **What `attachmentInfos` lists.** Thunderbird's C++ MIME code decides this, so the rules are measured, not read
  off source: on 159 with the Apple Mail, Outlook and odd-leaf mails of `spec/live/mail/`, on 162.0-1.fc45 and
  Debian's 153.7.0 ESR (2026-12-30) with these and the others that `spec/live/mailbox_spec.rb` has both in a folder
  and forwarded. It checks that the two lists agree and that each number opens the right part. More mails were
  tried by hand on that date, for the rarer cases below, and no spec has them. The two versions gave the same but
  where noted, and {ThunderbirdDesktop::ForwardedMail} follows the rules but where noted.
  - A **file name, or `Content-Disposition: attachment` alone**, lists a
    leaf at any depth: Apple Mail's PDF inside
    `alternative > mixed > [html, pdf, html]` too. A leaf with no name
    is listed as `Part 1.2`, after its part path; `filename=""` is no name.
    "Part" is translated (`mime.properties`; no other language tried).
  - **A forward without a name** is `<subject>.eml` if the forwarded mail's own `Content-Type` names a charset,
    as one of a single text does, and `ForwardedMessage.eml` if not, as with most multiparts, or without a
    `Subject`. Of a folded subject only the first line is taken; an empty one gives `.eml`. Not followed: a charset
    that Thunderbird doesn't know counts as none, and a forwarded mail that is itself just a `message/rfc822`, or
    has headers only, goes by a subject without any charset.
  - **Inside `multipart/related`** only an image that the HTML shows is left out, even one marked as an
    attachment: a direct child whose `Content-ID` is in an attribute, `src="cid:…"`, or whose `Content-Location`
    is, `src="logo.gif"`, of the first part. A `start` names another part for that, and if no part has its id,
    every image is listed. Listed are an image that no tag names, or only a style's `url()`, a
    percent-encoded `cid:` or another case of the id; TIFF, HEIC, EMF and other images a browser
    doesn't show; and any PDF, sound or other file, though the HTML names it. An `application/octet-stream` goes by its
    file name. The versions differ on an image named only in a comment, and on a named text or CSS that the HTML
    names: 162.0 lists them, 153.7.0 doesn't; JPEG XL is the other way round. The gem lists all of these.
    An image `inline` under `mixed` is always listed.
  - An **unnamed leaf** is body when it is text/plain or text/html, under
    `mixed` too (a trailing footer), or has no `Content-Type`, as a whole mail may. Of the others tried, `application/*` and `audio/*`
    are listed. Not listed, unless marked as an attachment: `image/*`, `text/*` (calendar, enriched, markdown, x-vcard),
    `message/delivery-status`, `message/global`, `message/news`, and anything but a forward that is an `alternative`'s rendition,
    like an invitation's `text/calendar`. So the HTML half of a newsletter's `alternative` is never listed.
  - A **`multipart/appledouble`**, a Mac's file as an `application/applefile` and then the file itself, is one
    attachment under the multipart's own number, and Thunderbird opens the file. The name and the type are the
    multipart's if it has a `Content-Disposition`, whose file name may also be on a part's, else those of the
    first of these whose `Content-Type` has a name: the multipart, the file, the `application/applefile`. With
    other than two parts, or as the whole mail, the parts are listed as in any multipart. Under `related`, or
    directly under `alternative`, 162.0 and 153.7.0 open the multipart's source; the gem always opens the file.
    No Apple program was asked: `spec/live/mail/budget-appledouble.eml` is made up in the form of theirs.
  - The **signature** of a `multipart/signed` isn't listed, named or not. Of the PDF beside the signed text, 162.0
    listed it and 153.7.0 didn't, but the signatures were made up; no real one was tried.
  - **`ForwardedMail` still differs** in these: it lists the unnamed leaves that Gloda leaves out, but for those under
    `related`, and the signatures, so a forwarded bounce has a `Part 1.2` before the returned mail. It doesn't list a forward
    that is an `alternative`'s rendition. A mail that is one unnamed file is `Part 1` to it, and to Gloda
    `""`, or `attachment.txt` for a text. A file name with raw Latin-1 in it, which only a `Content-Type`
    gives, is none to it. It lists an image that the HTML shows by its `Content-Location`, and a `multipart/appledouble`
    whose only names are its parts' `Content-Disposition`'s, that has no name, or whose file is a forward. One that has a
    `Content-Disposition`, but names only in its parts' `Content-Type`, has another type and maybe another part's name. Each of its numbers
    opens what it lists under it.
  - **An empty part counts** in the part numbers if an empty line ends its headers. One without that line, with or
    without headers, doesn't count, nor does what follows the closing boundary. A boundary may be of any bytes, not only
    ASCII. The `mail` gem counts otherwise and raises for such a boundary, so {ThunderbirdDesktop::MimeParts}
    splits a multipart. Not followed: when a multipart and one inside it have the same boundary, Thunderbird gives
    each part to the inner one until that is closed, and the gem to the outer, so a number opens another part.
  - A forward's text body is appended to the outer message's `c0body`
    with no separator, at any depth, as is any further text part of a mail.
- Ignore: `imConversations*`, `ext_mimeTypes`.

**The mozporter sharp edge.** Both FTS tables use Mozilla's custom `mozporter`
tokenizer, so a stock SQLite (CLI *or* the `sqlite3` gem) cannot `… MATCH …`
against them — it errors *"unknown tokenizer: mozporter"*. Worse, the gem's
precompiled SQLite (3.53.2) is built **FTS5-only**, so it can't even *open*
Gloda's fts3 `messagesText` (`no such module: fts3`). Registering a mozporter
tokenizer `.so` was tested and is a dead end on the default stack (it needs a
bespoke FTS3-compiled SQLite build, not just a loadable tokenizer). Escape:
read the plain `messagesText_content` columns directly (openable fine) and
build our own FTS5 over them — which is exactly what {ThunderbirdDesktop::Gloda}
does. (`c0body LIKE '%invoice%'` scanned cleanly, 234 hits, on the real box.)

**Freshness/consistency: the change counter.** `journal_mode=delete` (classic
rollback journal, no WAL), `user_version=30` (a drift anchor). The file change
counter (header bytes 24–27) is authoritative per commit here, bumped only on
unlock-after-write (a read never moves it). Measured: it bumps on *any* Gloda
write — **including read/star/tag flips during triage** (marking one message
unread advanced it +1), not only new-mail arrivals — because Gloda indexes
those as attributes. Consequence for the FTS5 rebuild: it re-fires during
ordinary triage, not just after a poll: a ~1 s papercut, kept, since a gate on
content would miss a move and a late body download, which Gloda writes in place
(why not: {ThunderbirdDesktop::Gloda}). The `-journal` is **transient, not persistently
retained** (probed: present in 1 of 3 idle samples, exactly while the counter
was mid-bump), so its presence is a valid "write in flight → retry" signal for
the snapshot bracket.

**Across a real poll** (testbed, Thunderbird 159, an IMAP poll bringing N new
messages to an offline INBOX, `-journal` sampled every 20 ms). Gloda indexes such
a message only once its body is local, so the burst starts at the body download,
not at the header fetch. It commits in batches, not per message: N=3 → +3, N=20
→ +2, N=100 → +2, N=400 → +3 on the counter. One transaction holds the
`-journal` for most of the burst, and it **grows with the poll, about 11 ms a
message**: 0.65 s at N=20, 1.1 s at N=100, 4.4 s at N=400. After that, nothing
for the next 40–60 s; a rerun of the 100-message poll held it 2.0 s. No fixed
retry budget covers every poll, hence
{ThunderbirdDesktop::DatabaseSnapshot} falls back to its older copy: during that
rerun, a search every 100 ms through one shared `Gloda` never failed. The two
that landed inside the window waited ~0.8 s and answered from the older copy,
and the first one after the burst took 0.27 s to copy and re-index. (In a headless session autosync never fetched the new bodies
on its own within 90 s; the measurement fetched them with
`downloadMessagesForOffline`, which is what autosync does.)

**Indexed is not yet committed.** Gloda commits what it indexed when its one-shot idle event fires, 3 s
after the last input, or itself if the user has been idle for 5 s when it finishes (`workBatch` and
`observe`, `GlodaIndexer.sys.mjs`). Finished in between, it waits for its next batch: headless, three
mails indexed 4.2 s after the start were committed at 12.4 s, by the first sweep, in 4 of 4 runs
(162.0-1.fc45, traced over Marionette, 2026-12-30). A message's `gloda-id` in the `.msf` is set only
after the commit, which is how `dev/testbed/js/sync.js` knows. So a mail that has just arrived may take
a while to be found; how long under a real user was not measured.

**What a script can ask of Gloda** (162.0-1.fc45, IMAP, 2026-12-30). `GlodaMsgIndexer.indexFolder` returns
false for Trash and Junk; `setFolderIndexingPriority(folder, 20)` includes Trash as its Properties do. With
`force` it lists every message, junk too (from the source). A mail marked as junk in the Inbox after it was
indexed, with `setJunkScoreForMessages`, **stayed in the index**, though the source has the notification
delete it; why is open.

**Gmail label fan-out (why dedup is mandatory).** Gmail exposes each label as
an IMAP folder, so a message with N labels yields N Gloda rows, as does one that is in N folders of any
other IMAP server (162.0-1.fc45 and Debian's 153.7.0 ESR, 2026-12-30).
**`[Gmail]/All Mail` is indexed** (`indexingPriority` 20, **5974 messages** —
the largest folder, vs. 8239 distinct Message-IDs / 9654 total rows → ~1415
duplicate rows). Search dedups by `headerMessageID` before the top-N cap. The
7 `-1` never-indexed folders are exactly Trash/Spam/Junk/Unsent across the
accounts — so a search skips Spam without trying —

**except `[Gmail]/Trash` is indexed at prio 20** (5 msgs), so that skip is
nearly, not perfectly, complete. (Also seen: 1571 rows with a null/blank
`folderID` — irrelevant to Gloda-only reads, which take the body from
`c0body`.)

## Mail: mbox on disk — where attachment bytes live

**Exchange** (server types `ews` and `graph`) stores mail as IMAP does, but under `Mail/`: an account made in
162.0-1.fc45 has `storeContractID` `berkeleystore;1`, `directory-rel` `[ProfD]Mail/<host>`, and folders
`ews://<login>@<host>/Inbox/Sub` in `Inbox.sbd/Sub`, each part percent-encoded in UTF-8, not in IMAP's UTF-7.
Its Trash is `trash_folder_path`, a path on the server, which is unset until Thunderbird has seen the folder.
Gloda takes its folders but the Trash. Asked over Marionette without a server (2026-12-30), so no mail in it
was tried.

Read only by {ThunderbirdDesktop::MessageStore}, for attachments and
a reply's headers; search and body reads stay on Gloda. Mail
is **mbox** (extensionless files, `file(1)` "Mailbox text"), under
`ImapMail/<server>/` (IMAP, subfolders nest via `<Folder>.sbd/`) and `Mail/`
(Local Folders, Feeds), each shadowed by a `<Folder>.msf` **Mork** summary.

- **Format:** CRLF line endings; the dash-prefixed `From - <ctime>` separator
  (not classic `From <addr>`); server-defined folder names (Gmail INBOX is
  uppercase — never hardcode); the `X-Mozilla-Status` **expunged** bit
  (`0x0008`) marks a deleted-but-not-compacted copy — common enough that a
  reader must skip it.
- **Which directory:** `prefs.js` is the only map from an account to its store
  directory (`mail.server.serverN.directory-rel` / `.hostname` / `.userName` /
  `.type`); a second account on one host gets a `-1` directory. The store kind
  is per server (`.storeContractID`, `…/berkeleystore;1` = mbox,
  `…/maildirstore;1` = one file per message); the global
  `mail.serverDefaultStoreContractID` was absent from `prefs.js` because
  Thunderbird ships it as mbox for every account type, POP3 and IMAP alike
  (159's `defaults/pref/mailnews.js`). Maildir is a per-account opt-in, so
  only mbox is read and a Maildir account is refused with a message. Should
  that change, the testbed indexes Maildir as-is (one file per message
  dropped into `<folder>/cur/`), and a `Message-ID:` header scan over its
  177 files took ~1 ms. Gloda's `folderURI`s are
  **not RFC 3986** (raw `[Gmail]` brackets and spaces — Ruby's `URI()` raises),
  so they are split by regex and percent-decoded.
- **Which message:** `messageKey` is the IMAP UID under `ImapMail/`, and the
  byte offset lives only in the `.msf`; whether it is an offset for local
  `Mail/` was not re-verified. So the reader finds a message by **scanning for
  its `Message-ID:` header**: ~0.5 s through a 440 MB `[Gmail]/All Mail` (warm
  page cache), fast enough that no offset memo is kept. A `Message-ID:` line
  inside a *body* (a forwarded mail) is skipped; the few Message-IDs seen twice
  in one mbox were byte-identical copies, so the first live one wins.
- **Coverage:** all 1088 attachment-bearing IMAP messages were in the offline
  store with full bodies. A message whose body was never offline doesn't reach
  this store at all: Gloda indexes it from headers alone, with `c0body` NULL
  and no `attachmentInfos`, even with the server reachable (testbed, 159: 14
  attachment mails in a folder with its Offline flag cleared). A NULL
  `c2attachmentNames` is the tell — a parsed message with none has `""` — which
  {ThunderbirdDesktop::Mailbox::Message#downloaded?} tells. Downloading the folder
  later makes Gloda re-index them with body and attachment list. "Not stored" is left for a copy gone from the offline
  store after Gloda indexed it with a body.
- **Read live, without a snapshot:** an mbox has no SQLite-style lock, and a
  multi-GB copy per read is absurd. Thunderbird appends new mail and compacts
  by renaming a new file over the old, so one fd held for the whole scan stays
  self-consistent; a message appended mid-read is not in Gloda yet anyway.

## Calendar stores (`calendar-data/`)

Three sibling DBs: **`cache.sqlite`** (cached network/CalDAV calendars),
**`local.sqlite`** (`storage`-type local calendars), `deleted.sqlite`
(`cal_deleted_items` sync tombstones). **The data gate:** a CalDAV calendar
keeps events **in memory only** unless "Offline Support" (`cache.enabled` in
`prefs.js`) is on — so all three can be empty while the UI shows full
calendars. Enabling it populated `cache.sqlite` to **62 MB / 5414 events** and
it mirrors `local.sqlite`'s schema exactly (`cal_calendar_schema_version=23`;
`user_version` is 0 — gate on the table, not the pragma). It is 23 in Debian's 153.7.0 ESR and in
162.0, and 24 in 163.0b4, where an empty one reads fine; what changed isn't known (first
starts, 2026-12-30). A missing column raises {ThunderbirdDesktop::UnsupportedSchema}, but one that keeps
its name and changes its meaning, say a date in milliseconds, is read wrong in silence: only a test with
real events on that version finds it, and CI meets 24 when Fedora ships 163.

**Which calendars are on disk** (source of 162.0, `CalCalendarManager.sys.mjs`, 2026-12-30): a `storage` one, and
one with `cache.enabled`. So is any whose provider sets `cache.always`, an add-on's say, which `prefs.js` doesn't
tell; its events in the store do, so without any it is taken for one that isn't stored. Its properties have no
Offline Support to turn on (source of 162.0 and 153.7.0 ESR, `calendar-properties-dialog.js`, 2026-12-30).
Without a `type` and a `uri` a calendar is dropped at the next
start. {ThunderbirdDesktop::CalendarRegistry} goes by these, so that a search names what it didn't see.

**Which rows count** (the same source, with `CalStorageModelBase.sys.mjs`): those of a calendar in `prefs.js` that
isn't `disabled`, as a `disabled` one shows no events in Thunderbird but keeps its rows.

**Who switched it off** (the same source, with `CalDavCalendar.sys.mjs` and `CalICSCalendar.sys.mjs`): the user's
choice is `disabled` = `true`. Thunderbird writes the string `"true"` when the server answers ICS with a 4xx or 5xx
but 404, or CalDAV's check of the address with a 4xx, a failed login included; and when the user rejects a redirect
of that check. The check is CalDAV's first request after a start, and comes again at the refresh after a failed one.
With the add-on missing it writes `true`. Where it means to try again it also sets `auto-enabled`, `"true"` or `true`
alike, and drops both once it has made the calendar at a start, or with the add-on back; not after ICS's 410 or a
rejected redirect. So `"true"` or `auto-enabled` tells its doing from the user's, and a search names such a calendar;
only a new profile's "Home", which it makes with `true`, passes for the user's. Seen on 162.0 and 153.7.0 ESR
(testbed, 2026-12-30): a 403 to CalDAV or ICS set both to `"true"`, as did a 401 once the login prompt was cancelled;
for a CalDAV calendar that had worked since the start, the second refresh with a 403 did. A 410 set both for CalDAV,
only `disabled` for ICS, as did a rejected redirect for CalDAV.

**Rows of a removed calendar** (the same source): turning Offline Support on or off removes the calendar and adds
it under a new id. A removed one is out of `prefs.js` at once, while its rows are deleted in the background, where a
failure is only logged. So the rows of an id that `prefs.js` doesn't have are leftovers, and counted they could show
events twice. Seen on 162.0 from Fedora (testbed, 2026-12-30): right after the switch the old rows were gone;
switching a calendar off reached `prefs.js` a moment later, not at once.

**Without its add-on** the user can't switch a calendar on: the list has no Enable button for it, its properties no
checkbox. Thunderbird does it, unless the user had switched it off before, as soon as the add-on registers its
provider again, without a restart (source of 162.0 and 153.7.0 ESR, `calendar-management.js`,
`calendar-properties-dialog.js` and `CalCalendarManager.sys.mjs`; tried on both with a provider that a script
registered, not a real add-on, 2026-12-30).

`cal_events` is normalized columns, not opaque ICS:

- `cal_id` (the calendar's registry UUID → `prefs.js`
  `calendar.registry.<uuid>.{name,type,uri,cache.enabled}` for human name +
  `storage`/`caldav` type), `id` (event UID), `title`.
- `event_start`/`event_end` — **PRTime µs of the UTC instant** (confirmed on
  5414 events: sane 2010→2031 histogram; times read as business hours only
  under UTC→local; user-confirmed against the live UI — a 10:00 meeting reads
  10:00 local, not 07:00 UTC). Displayed via the `_tz` column.
- `event_start_tz`/`event_end_tz` — a tzid string, and the two **can differ**
  (cross-zone events). Valid forms, all meaningful: Olson names
  (`Europe/Helsinki` dominant), literal **`floating`** (wall-clock; every
  all-day event uses it), **`UTC`**, rare fixed-offset **`GMT+0300`**. Default
  defensively even though no null was observed. An imported `DTSTART` without
  a `TZID` is stored `floating`; an Olson `TZID` with no `VTIMEZONE` block is
  resolved by name (Thunderbird 159). A `TZID` that the file's own `VTIMEZONE` defines is stored as it
  is, and the definition is not: Outlook's `Central Europe Standard Time`, say, which
  {ThunderbirdDesktop::WindowsZones} translates (162.0-1.fc45, 2026-12-30).
- `flags` = calStorageCalendar's `CAL_ITEM_FLAG` bitfield (verify against
  comm-central before relying on a bit): 2=attendees, 4=properties, **8=all-day**,
  16=recurrence, 32=exceptions, 64=attachments, 128=relations, 256=alarms,
  512=recurrence-id-all-day. **All-day = bit 8** — airtight (a clean diagonal:
  126 rows, `flags&8` ⟺ midnight-aligned start ⟺ `tz=floating`, zero
  off-diagonal). All-day DTEND is iCal **exclusive** (1-day event spans exactly
  1 day), so render `[start, end − 1 day]` and don't zone-convert. An event without a DTEND is stored
  with one, a day after an all-day start; an all-day DTEND that equals its DTSTART, which RFC 5545
  forbids, is stored as it is (source of 162.0, `CalEvent.sys.mjs`, 2026-12-30). `Calendar` takes
  that for one day.
- `ical_status`, `priority`, `privacy`, recurrence fields. **`recurrence_id`**
  is the fold key: a recurring series is stored as a *master* row
  (`recurrence_id` NULL, `flags & 16` set, RRULE in `cal_recurrence`) **plus one
  row per modified occurrence** ("exception") — same event UID, distinct
  `recurrence_id` (the occurrence's PRTime), and *no* `flags & 16` bit. So a
  per-row recurrence filter on `flags & 16 = 0` leaks every occurrence under
  "single" and floods plain search with the same event; `Calendar#search` folds
  rows by UID (`#fold_series`) and classifies the *series* recurring if any row
  is a master or an occurrence.
- The master's `event_start` is the series' **first** occurrence; no row holds
  any later one that wasn't edited. So a date range can't select a master:
  `Calendar#search` fetches every master alongside the range's rows and
  `Recurrence` expands it; a search without a range dates it at
  its current occurrence instead. An edited occurrence's `recurrence_id` is the
  instant it replaces, so the expansion drops that date and the row reports it
  (`D_recurrence_expansion`). It stays the same however often the occurrence is
  moved, so a hit's id names the occurrence by it.
- An occurrence ends at its start's **wall clock** plus the master's length in elapsed time, so a 22:00–06:00
  shift ends at 06:00 also on the nights the clocks change (source of 162.0, `createProxy` in `CalEvent.sys.mjs`,
  its `Ical.sys.mjs` run on both nights, 2026-12-30). `Recurrence#finish` does the same. So where the *first*
  night is the one of nine hours, every occurrence ends at 07:00, in Thunderbird too.

Companions: `cal_todos` (VTODO, same shape); `cal_properties(item_id, key,
value, recurrence_id, recurrence_id_tz, cal_id)` (DESCRIPTION, LOCATION, …), where an
edited occurrence has a complete set of its own under its `recurrence_id`, what the edit left
alone included, and a NULL `value` for a property it removed (testbed, Thunderbird
162.0-1.fc45, edited over Marionette, 2026-12-30); `cal_recurrence(item_id, cal_id,
icalString)` holds a series' `RRULE` / `EXDATE` / `RDATE` content lines
verbatim, one per row, `EXDATE` and `RDATE` with their `TZID` param;
`cal_attendees`/`cal_alarms`/`cal_relations`/`cal_attachments` are likewise
iCal-shaped `icalString` fragments.

An imported edited occurrence that has no location gets no `LOCATION` row, rather than a NULL one (162.0-1.fc45,
2026-12-30).

A new profile has a local calendar, "Home" in English, made while the main window loads, and `disabled` until the
user turns it on (`initHomeCalendar`, source and first start of 162.0, 2026-12-30). Another needs only its preferences: `calendar.registry.<id>.type` = `storage` and `.uri` =
`moz-storage-calendar://`, with the id in `calendar.list.sortOrder`. An event added to it over Marionette is in
`local.sqlite` (162.0-1.fc45, 2026-12-30).

## Address books (`abook.sqlite`, `history.sqlite`, `abook-1.sqlite`, …)

Written by 162.0-1.fc45 and Debian's 153.7.0 ESR alike, through Thunderbird's own modules (2026-12-31), unless an
entry says that it was only read in 162's source. The gem's reader is {ThunderbirdDesktop::AddressBooks}.

- **A book is an SQLite file in the profile folder**, `user_version` 4, WAL, locked while Thunderbird runs, with new cards
  in the `-wal`. `properties(card, name, value)` has a row per property: `DisplayName`, `FirstName`, `LastName`,
  `NickName`, `PrimaryEmail`, `SecondEmail` and `_vCard`; an empty one has no row. A card from before version 4 may
  have no `_vCard` (read).
- **A third address is only in `_vCard`**, as an `EMAIL` line. Thunderbird writes the vCard anew, in the version it came in
  (3.0 or 4.0), with names of properties in capitals, groups kept (`ITEM1.EMAIL;TYPE=INTERNET,pref:…`) and lines folded.
- **`prefs.js` says which books there are**: `ldap_2.servers.<id>.dirType` (101 a local one, 102 CardDAV), `.filename` and
  `.description`, its name. An LDAP directory has a `.filename` but no `dirType`. The Personal Address Book (`pab`) and
  Collected Addresses (`history`) are default preferences, so `prefs.js` has only what changed, as a new name.
- **A removed book loses its prefs and its file.** An upgrade leaves backups such as `abook.v3.sqlite` (read).
- **Collected Addresses gets whom the user sends mail to**, under the name the mail has for them, but a mailing list
  without one: a reply to `Jon Snow via Dev <dev@lists.example>` left a card with only the address, while `Zed Quux`,
  `Mono` and `Lind, Pia` kept theirs. Thunderbird drops a name with ` via ` in it, and any name of a Reply List, as it "may
  contain the sender's name" (`_collectAddressesToAddressBook` in `MessageSend.sys.mjs`: read in 162; of the ESR, only
  that its `omni.ja` has the test for ` via `).

## SQLite locking

Thunderbird opens its DBs with `locking_mode=EXCLUSIVE`, so a plain
`-readonly` open fails *"database is locked (5)"* while it runs — **even for
WAL stores** (the calendar DBs are WAL, and WAL readers are still shut out).
`immutable=1` is the universal lock-bypass; for a WAL store it reads
as-of-last-checkpoint. Right after the 62 MB sync the `-wal` held ~1 MB and
`immutable=1` saw all 5414 events — but that is a busy DB. **A handful of new
rows stays in the `-wal` until Thunderbird quits** (testbed, Thunderbird 159: an
event added live sat in a 2.3 MB `-wal`, invisible to `Calendar#search`, and
appeared after the clean quit's checkpoint). So an `immutable=1` read misses
it, and {ThunderbirdDesktop::DatabaseSnapshot} copies the `-wal` beside the
main file and opens the copy normally. With `locking_mode=EXCLUSIVE` there is
no `-shm` to copy; SQLite rebuilds it from the WAL, even on a read-only open.
Live check: `dev/testbed/js/add-event.js` during a session, then
`Calendar#search` for "Live event".

## Platform confinement (snap `home` interface)

Mapped by staging a probe `.ics` in three spots and opening each in a
snap-confined Thunderbird:

| Location | Readable by snap TB? |
|---|---|
| snap-owned area (`~/snap/thunderbird/common/…`) | **yes** |
| hidden home dir (`~/.cache/…`) | **no** |
| non-hidden home (`~/…`) | **yes** |

The recalled dotfile restriction is real: the `home` interface grants
non-hidden `$HOME` files, not dotfiles. **Sharp UX edge:** a blocked path does
*not* error — the `.ics` import wizard opens and reports "no events available"
(it read an empty file) — so staging correctness can't lean on error
detection. Consequence: a snapshot may live in hidden `~/.cache`, as only we
read it, but a draft must be staged where the
confined TB reads (snap-owned area, or a non-hidden `$HOME` dir); the two dirs
can't be shared on snap. Re-checked on 162.0 (2026-12-30): an `.eml` in
`~/.cache` opens no compose window at all, and one in the snap-owned area does.

**The Flatpak** sees `~/Downloads`, `~/.gnupg` and its own `~/.var/app/<id>/`, at the same path as outside, and
no other part of the home. An `.eml` and an `.ics` in a folder of its profile open, as does a `mailto:`
(162.0 and 153.9.0, 2026-12-30).

## Hand-off mechanics: opening a draft

- **Without a mail account no draft opens**, not even a `mailto:`, and nothing
  says so (snap 153.9.0, headless, 2026-12-30).
- **A headless Thunderbird can't be reached by a second launch:** that one waits
  some 5 s and exits, and nothing opens (Fedora's 162.0, 2026-12-30). On a
  display it is.
- **Compose → `mailto:` URI (built).** `thunderbird 'mailto:to@…?cc=…&bcc=…&subject=…&body=First%0ASecond'`
  opens a pre-filled compose window, percent-decoding cleanly (`%0A`→newline,
  `%20`→space), populating subject + cc + **bcc**, reusing the running
  instance. Chosen over `-compose` after `body='A%0AB'` rendered the literal
  `A%0AB` — but that is `-compose`'s single-quoted *raw literal*; a bare or
  `"…"` value is percent-decoded, and `body=A%0AB` is two lines (Thunderbird
  160, the compose window's `GetArgs`, testbed 2026-11-23). Because the transport is a URI, every field
  value must be percent-encoded so an attacker-authored body can't smuggle a
  hidden `&bcc=` — see {ThunderbirdDesktop::MailtoUri}. It is launched
  detached ({ThunderbirdDesktop::Launcher}).
- **One address in a draft can open as two.** An encoded word is decoded before the recipients are split
  at commas: `=?utf-8?q?eve=40evil.example=2C?=a@x.example` opens as `eve@evil.example, a@x.example`, in a
  `mailto:`'s `to` and `bcc`. Its `to`, but not its `bcc`, is also percent-decoded a second time:
  `a%2540x.example%252Ceve@evil.example` opens as `a@x.example, eve@evil.example`. So
  {ThunderbirdDesktop::InvalidAddress} refuses `=?` and `%` (162.0, over Marionette, 2026-12-30).
- **Create event → `.ics` import (built).** `thunderbird <path.ics>` opens TB's
  "Import Calendar file" wizard as a new tab (running-instance reuse): a 4-step
  flow ending in **Confirm**, with a **target-calendar picker** at step 3.
  **No silent import** — Cancel leaves nothing behind. So TB's UI owns the
  commit *and* the human picks local-vs-CalDAV (i.e. no-egress-vs-egress). The
  `.ics` is built by {ThunderbirdDesktop::IcsEvent} (RFC-5545 field escaping is
  the injection defense), staged in {ThunderbirdDesktop::Outbox}
  (confined-readable, **not** the hidden `~/.cache` snapshot dir — see § "Platform
  confinement"), and handed off by the shared {ThunderbirdDesktop::Launcher}
  (the same detached `setsid --fork` launch compose uses).
- **An import into a CalDAV calendar can still mail invitations — the server's.** The
  wizard's commit is `CalendarFileImporter.startImport`: one `addItem` per item, a plain PUT,
  no iTIP from Thunderbird. But an RFC 6638 `calendar-auto-schedule` server schedules *on the
  PUT* when the `ORGANIZER` is the calendar's owner: Cyrus mailed an outside `ATTENDEE` an
  iMIP `REQUEST`, put a same-server attendee's invitation into their scheduling Inbox *and*
  their calendar, and mailed a `CANCEL` on DELETE. Two shapes stop it: `SCHEDULE-AGENT=CLIENT`
  on an `ATTENDEE` (RFC 6638 §7.1) stops all three for that attendee, and an event with no
  `ORGANIZER` isn't a scheduling object at all. Thunderbird's import keeps the parameter in
  its PUT and adds no `ORGANIZER`. **A later edit in Thunderbird's event dialog strips the
  mark:** its Save calls `cal.itip.adaptScheduleAgent`, which on an auto-scheduling calendar
  whose iMIP identity is the organizer (and `forceEmailScheduling` off, the default) deletes
  `SCHEDULE-AGENT=CLIENT` from every attendee, so the server then mails each one a *first*
  `REQUEST`. Import never calls it. The wizard selects the first event and shows its details,
  attendees included.
  A rootless Cyrus 3.12 beside the testbed, Thunderbird 160, 2026-11-21; the import ran the
  wizard's own two calls over Marionette, and the dialog's Save was replicated, not clicked.
  Not seen: Sabre (Nextcloud, Baikal), iCloud, Google — Google's the likeliest to ignore it.
  So {ThunderbirdDesktop::IcsEvent} writes no attendees
  (`pikuri:D_no_calendar_attendees`).

- **Reply → a staged draft `.eml` (built).** {ThunderbirdDesktop::ReplyDraft}
  writes one text/plain part marked `X-Unsent: 1`, staged as the `.ics` is
  ({ThunderbirdDesktop::Outbox#stage}); `thunderbird <path.eml>` opens it as
  a draft (compose type 9). Measured against the alternatives (Thunderbird
  161, testbed, 2026-11-27, a real Send Later as ground truth):
  - A `mailto:` threads (`References=` + `In-Reply-To=`; Thunderbird appends
    the latter without deduplicating), but opens from the **default identity**
    whatever account the mail reached, ignoring `from=` and the selected
    folder, so a reply would reveal the other address. And it composes HTML
    when the identity does (the default), so Send's plain-text downgrade
    space-stuffs each `> ` line into literal text and re-wraps a long one
    without its `> `.
  - `-compose` takes `preselectid=` / `from=` but has no threading key, and
    `-compose "type=1,originalMsgURI=…"`, Thunderbird's own reply, drops
    `body=` and `message=`: it can't carry a text of ours (160).
  - The draft opens from the identity its `From` names, keeps `References`
    (Send derives `In-Reply-To` from its last entry), and opens in the
    **plain-text editor** whatever the identity's default, which turns the
    `> ` lines into a quote block: they go out as real quote lines.
  - Thunderbird reads the file once, at open, and never writes or deletes it;
    Send still works after it is gone, so reap-at-exit holds.

- **A draft's file that isn't there raises an alert** in Thunderbird, which waits for the user to close it
  (testbed, Thunderbird 160, 2026-11-23). So {ThunderbirdDesktop::Outbox} is closed when the program exits,
  not after the launch.

All only open a window; the user reviews and commits.

Re-confirmed on Thunderbird 159 under Xvfb (testbed, 2026-11-13):
{ThunderbirdDesktop::Launcher}'s `setsid --fork thunderbird mailto:…` remoted into the running instance and
opened a compose window with From, To, Subject and the multi-line body intact;
an `.ics` path opened the import wizard. No second instance started. On 161
(2026-11-27) a reply's staged `.eml` did the same, opening as a draft from the
identity its `From` names, its quote shown as one.

## Files never touched

The guarantee is an **allowlist, not a blocklist**: the backends open only
`global-messages-db.sqlite`, `calendar-data/*.sqlite` and the address books that `prefs.js` names, each an `*.sqlite`
in the profile folder itself (plus their snapshot copies), discovery reads `profiles.ini`, `compatibility.ini` and `prefs.js` (its `mail.server.*` and
`mailnews.database.global.indexer.enabled` lines only — passwords live in
`logins.json`, not there), and the attachment reader and the reply read its
account graph — the `mail.server.*`, `mail.account.*`, `mail.identity.*` and
`mail.accountmanager.defaultaccount` lines ({ThunderbirdDesktop::Accounts}) —
and the mbox files under `ImapMail/` and `Mail/`. The calendar search reads its `calendar.registry.*` lines
({ThunderbirdDesktop::CalendarRegistry}), the contact search its `ldap_2.servers.*` ones. Nothing else in
the profile directory is ever opened, and outside it only the default preferences: the program's
own `defaults/pref/*.js` and an admin's under `/etc/thunderbird/` — so no enumeration of what-to-avoid is load-bearing,
and a wrong name below changes nothing.

For orientation, the profile dir (the same dir as the Gloda file) also holds
the credential/secret stores this gem stays clear of: the NSS key/cert databases
`key4.db` + `cert9.db`, saved passwords `logins.json` + `logins-backup.json`,
and Thunderbird's OpenPGP key material (including
`encrypted-openpgp-passphrase.txt`). These names are **recalled from the
Firefox/Thunderbird profile layout, not probe-confirmed and not exhaustive**
(verify against a real profile if it ever matters — but it doesn't, given the
allowlist). Browser/telemetry cruft (`places.sqlite`, `cookies.sqlite`,
`favicons.sqlite`, `storage/`, `datareporting/`, …) is likewise untouched.
