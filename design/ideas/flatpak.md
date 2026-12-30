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

## Reading

- **Where is the profile?** Somewhere under `~/.var/app/<id>/`: `.thunderbird/`, or `config/thunderbird/`
  since Thunderbird moved to the XDG folder. To be measured for each id.
- **Old profiles stay behind.** The ids changed in 2026, and how a profile is carried over isn't known here.
  "Two roots with a mail account" would raise far more often than after the move from the deb to the snap.
- **Is the search on?** `compatibility.ini` names the program's folder as the sandbox sees it (`/app/…`),
  which the host has elsewhere, under `flatpak info --show-location`. Unmapped, the setting is `:unknown`.

## Opening a draft

- **Launch:** there is no `thunderbird` on the `PATH`; `flatpak run <id> <arg>` instead, detached the same
  way. A `mailto:` needs nothing more.
- **A draft's file** must lie where the sandbox can read it: `~/.var/app/<id>/` is the snap's trick over
  again, and `flatpak run --file-forwarding` the official way. To be tried, the `.ics` wizard too: the snap's
  says "no events" when it can't read the file.

Reading can ship first; until then a caller must be able to tell that drafts won't open.

## Testing

Flatpak inside podman is doubtful, as bubblewrap wants namespaces of its own. A GitHub runner is itself a
VM, so installing Flatpak on it is worth the first try; else a local VM.

## Open

- `Q_two_ids`: both the monthly and the ESR installed and used. Raise, as for two roots today, or take the
  one used last (`compatibility.ini`)? Discovery never guesses so far.
