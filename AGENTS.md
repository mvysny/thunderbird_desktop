# thunderbird_desktop — AGENTS.md

## What this is

Work with the Thunderbird on your computer from Ruby: search and read its mail, contacts and
calendars, and open a new mail, a reply or an event in it for you to review. It works through
Thunderbird's own files and command line. It never touches the network, never sends or imports
anything itself, and never changes Thunderbird's own data.

## Promises

- **The user commits, never the gem.** It opens a window; it never sends, never imports, and never writes to Thunderbird's own files.
- **No network.** No IMAP, SMTP or CalDAV.
- **It knows nothing of LLMs.** Facts about Thunderbird live here; what to tell a model or a user about them is the caller's.

## Design docs

| File | Owns | Loaded |
|---|---|---|
| `README.md` | the pitch, a tour of the public API, why a mail isn't found, the versions tested | — |
| `CHANGELOG.md` | what each release changed for the gem's users; such a change adds its line under Unreleased | — |
| `CONTRIBUTING.md` | what to install to develop it, the steps to cut a release | — |
| `AGENTS.md` (this) | promises, invariants, the module map, conventions, commands | every turn |
| `design/thunderbird.md` | what Thunderbird does on disk and takes on its command line, each fact with version and date | lazy |
| `design/decisions.md` | why this and not that — `D_` entries, FAQ-shaped | lazy |
| `design/ideas/` | not yet decided — one file per idea, `ls` is the index, `waiting/` for what can't start yet, deleted on graduation | transient |
| doc comments | what one symbol does and why it is shaped so | at the symbol |

Every fact lives in exactly one of these; the others link to it. A `pikuri:D_…` is an entry of
[pikuri](https://github.com/mvysny/pikuri)'s `design/decisions.md`.

## Invariants

- **Never query a live Thunderbird database.** Thunderbird holds it locked; every query goes to a `DatabaseSnapshot`'s copy.
- **Files are opened by an allowlist**, `design/thunderbird.md` § "Files never touched"; a new one is added there first.
- **Only `Outbox` writes beside Thunderbird's data**, in a folder of the caller's name; everything else writes to the cache folder the caller gave.
- **Every value that joins a URI, an `.eml` or an `.ics` is escaped by its builder.** The text is hostile, and an unescaped line break adds a recipient.
- **Marionette is for tests only.** It gives any local program full control of the user's mail.
- **A log line carries no query, address, subject or body.**
- **Results are `Data`, failures a `ThunderbirdDesktop::Error`** whose message a user can be shown. "Nothing found" is never the answer about mail or a calendar that couldn't be searched.
- **No dependency on a pikuri gem**, in `lib/` or the specs.

## Module map

- `lib/thunderbird_desktop/` — `Profile` and `Accounts` find things. `Reader` reads, through `Mailbox` (over `Gloda::Mail`, `MailFolder`, `MessageStore`, `MimeParts`, `Reply`), `Contacts` (over `AddressBooks` and, as `Gloda::Mail` is, `Gloda::People`) and `Calendar` (over `Recurrence`, `CalendarRegistry`); `DatabaseSnapshot` copies for them. `Drafts` opens what `MailtoUri`, `ReplyDraft` and `IcsEvent` build, through `Outbox` and `Launcher`. `Testing::FakeProfile` writes a profile and `Testing::FakeDrafts` records drafts, for tests, ours and other programs'; never eager-loaded.
- `spec/thunderbird_desktop/` — on fixtures; needs no Thunderbird.
- `spec/live/` — against this machine's Thunderbird; `mail/` and `calendars/` are what `mailbox_spec.rb` reads; `people_spec.rb` has odd `From` and `To` headers.
- `dev/testbed.rb` — `Testbed`, for the live specs only: has a real Thunderbird download and index a mailbox, and store events. We write only its input, never its stores.

## Conventions

- **Ruby 3.3+**, plain classes, `class X < Data.define(…)` value objects, `# frozen_string_literal: true` everywhere.
- **Zeitwerk**, one constant per file named after its path; no `require_relative` in `lib/`.
- **YARD on every method, constant and `Data` member**, with concrete types: sord compiles the tags into `sig/thunderbird_desktop.rbs`, shipped in the gem and never edited by hand. The `mail` gem is `::Mail` in a tag, as `Mail` is `Gloda::Mail` to sord.
- **The public API is the README's tour**: what it uses, the types that returns, the errors that raises. A new high-level call gets a snippet there; what only the gem calls is `@api private`.
- **Tests: rspec-core with minitest-style asserts**; no RSpec matchers, no rspec-mocks.
- **A fixture is a `Testing::FakeProfile`**; SQL by hand only for a row it can't write, a broken or odd one, into its tables. It takes flags and priorities from `lib/`, so a spec of what such a value means writes Thunderbird's own number.
- **Never test on a real profile.** Real mail in a log or a transcript is a leak; a live spec uses a throwaway home.
- **Fedora is the base**, for development and CI; other packagings are extra.
- **Two Thunderbird versions are tested**, the latest and the latest ESR; the README claims no other.
- **Pre-1.0: break APIs freely.** pikuri-thunderbird and Puri are the users to update.

## Commands

- `bundle exec rake` — specs on fixtures, rubocop, `sig/` from the YARD tags, then `design/verify_design_tripwires.sh`; CI runs it on Ruby 3.3, 3.4 and 4.0 and fails on a `sig/` diff (`.github/workflows/ci.yml`).
- `bundle exec rake live` — starts the installed Thunderbird headless in throwaway homes, empty and with a small mailbox, and stops it; fails at once as root or if a program it needs is missing (`spec/live/live_helper.rb`, `CONTRIBUTING.md` § "Developing"); CI runs it in a Fedora container (the latest), a Debian testing one (the latest ESR), on Flathub's Flatpak of each and, without the mailbox, on the snap. `rake live:flatpak`, or `THUNDERBIRD_FLATPAK=<app id>`, runs them on Flathub's instead (`CONTRIBUTING.md` § "On the Flatpak"). Never on your own snap (`CONTRIBUTING.md` § "On Ubuntu's snap").
- `bundle exec rspec spec/thunderbird_desktop/profile_spec.rb:42` — one test.

## Skills this project follows

- **Ruby:** the YARD → sord setup, the test style and the `rake` gate are the `ruby` skill's.
- **Doc comments** say what a symbol does, by example first, and why it is so: the `writing-rdoc` skill.
- **An idea file is temporary:** graduation is not done until the file is gone and its nuggets are in the homes the table above names. The `ideas-folder` skill has the procedure.
- **This doc layer** — the loaded file, the lazy `design/` files, the tripwire — is the `design-docs` skill's shape.

## Maintenance of this file

Loaded every turn; cap 34 KB. Over it, in this order:
delete what has no home — status, history, class lists, what the code already says; trim
each line to its fact plus one clause and send the explanation home — why →
`design/decisions.md`, how across symbols → `design/architecture.md`, how in one symbol →
its doc comment, what upstream does → `design/research.md`; only then a module's own
`AGENTS.md`, peripheral modules first, never the core. Never paraphrase a lazy entry into a
line here. `design/verify_design_tripwires.sh` checks the cap and the cites.
