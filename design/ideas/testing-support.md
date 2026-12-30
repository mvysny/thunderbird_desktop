# Test support for programs that use this gem

**Begun:** `Testing::FakeProfile` writes a small profile that the real `Reader` opens, and `Testing::FakeDrafts`
stands in for `Drafts`.

## Next

1. **Our other specs that `CREATE TABLE` by hand** onto `FakeProfile`: `mailbox_spec`, `mail_folder_spec`,
   `contacts_spec`, `gloda_spec`, `gloda/mail_spec`, `calendar_spec`. What tests a broken or odd row keeps its SQL.
2. **pikuri's tool specs**, the first user outside. They tell what is missing.

## Missing from `FakeProfile`, until somebody needs it

- A mail from a whole `.eml`; an HTML body.
- A second account, Local Folders, a second identity.
- A search that is off, and no index at all: `prefs.js` and the index file can be changed by hand.
- An organizer, an answer other than accepted, one occurrence of a series moved.
