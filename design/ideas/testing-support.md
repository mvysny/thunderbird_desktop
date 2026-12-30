# Test support for programs that use this gem

**Begun:** `Testing::FakeProfile` writes a small profile that the real `Reader` opens; `reader_spec.rb` is on it,
and `spec/live/first_start_spec.rb` checks its columns against a real Thunderbird's.

## Next

1. **`FakeDrafts`**, and its lines in the README's "Test your own program". `Drafts` is three methods that return
   nothing, so it keeps what it was called with, for the test to look at, and still runs the real builders, so
   that a bad argument fails there too.
2. **Our other specs that `CREATE TABLE` by hand** onto `FakeProfile`: `mailbox_spec`, `mail_folder_spec`,
   `contacts_spec`, `gloda_spec`, `gloda/mail_spec`, `calendar_spec`. What tests a broken or odd row keeps its SQL.
3. **pikuri's tool specs**, the first user outside. They tell what is missing.

## Missing from it, until somebody needs it

- A mail from a whole `.eml`; an HTML body.
- A second account, Local Folders, a second identity.
- A search that is off, and no index at all: `prefs.js` and the index file can be changed by hand.
- An organizer, an answer other than accepted, one occurrence of a series moved.

## Open question

- `Q_before_release`: `FakeDrafts` in 0.1.0 or after it? Lean: before, as pikuri's move to this gem is its first
  use.
