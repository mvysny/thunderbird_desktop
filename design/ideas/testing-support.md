# Test support for programs that use this gem

**Begun:** `Testing::FakeProfile` writes a small profile that the real `Reader` opens, and `Testing::FakeDrafts`
stands in for `Drafts`.

## Next

**Our other specs that `CREATE TABLE` by hand** onto `FakeProfile`, as `calendar_spec` and `contacts_spec` are:
`gloda/mail_spec` first, then `mailbox_spec`, `mail_folder_spec` and `gloda_spec`, where little but the schema can go.
What tests a broken or odd row keeps its SQL, on `FakeProfile`'s tables and with the columns named, as theirs are
fewer and in another order. `FakeProfile` takes constants from `lib/` (flags, priorities), so a spec of what such a
value means writes Thunderbird's own.

## Missing from `FakeProfile`, until somebody needs it

- A mail from a whole `.eml`; an HTML body.
- A second account, Local Folders, a second identity.
- A search that is off, and no index at all: `prefs.js` and the index file can be changed by hand.
- An organizer, an answer other than accepted, one occurrence of a series moved.
