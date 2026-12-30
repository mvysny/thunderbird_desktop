# Support Thunderbird's Flatpak

The README says that it isn't supported: `Profile` doesn't look there. The only route many users of an
immutable distro have.

## What is known (Flathub, 2026-12-30)

| App id | Version | |
|---|---|---|
| `org.mozilla.thunderbird` | 162.0 | the monthly release |
| `org.mozilla.thunderbird_esr` | 153.9.0 ESR | the ESR |
| `org.mozilla.Thunderbird` | 140.10.2 ESR, 2026-05-07 | end of life; Flathub names the ESR one as its replacement |

All three may read and write `~/Downloads`, and otherwise only their own `~/.var/app/<id>/` and a few
folders for GPG; not the rest of the home.

## Tested already

`rake live:flatpak` runs every live spec on the first two, in CI too. It tells the gem where the profile is
and how to start the app, which is what is left to build: `spec/live/flatpak.rb` has both. The facts are in
`design/thunderbird.md`.

## Reading

- **The roots** are `~/.var/app/<id>/.thunderbird`, for the third id not tried.
- **Old profiles stay behind.** The ids changed in 2026, and how a profile is carried over isn't known here.
  "Two roots with a mail account" would raise far more often than after the move from the deb to the snap.
- **The search setting is `:unknown`** unless switched off, as `/app/lib/thunderbird` isn't there outside of the
  sandbox. `flatpak info --show-location <id>` says where the host has it, under `files/`.

## Opening a draft

- **Launch:** there is no `thunderbird` on the `PATH`; `flatpak run <id> <arg>` instead, detached the same
  way. `Launcher` takes one executable today, and the specs give it a script.
- **A draft's file** opens from the profile, where `Outbox` puts it already.

Reading can ship first; until then a caller must be able to tell that drafts won't open.

## Open

- `Q_two_ids`: both the monthly and the ESR installed and used. Raise, as for two roots today, or take the
  one used last (`compatibility.ini`)? Discovery never guesses so far.
