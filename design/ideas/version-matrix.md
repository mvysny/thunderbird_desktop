# Say which versions work, and test them: the latest and the ESR

The README's "Tested with" has one row. It should say what is supported and be filled by CI: what isn't
tested isn't called supported.

## Two kinds of version

- **Thunderbird's**, which a user knows.
- **Its stores'**, which decide whether we can read them. There is no single profile version: Gloda has
  `PRAGMA user_version`, 30 in 162.0; the calendar has `cal_calendar_schema_version`, 23 when probed.
  `compatibility.ini` tells which Thunderbird used the profile last.

A row: Thunderbird, package, Gloda schema, calendar schema, what was tested, when. `rake live` prints the
first three already.

## Where each version comes from (2026-12-30)

| Version | Source | Runs in |
|---|---|---|
| 162.0, the latest | Fedora 45's updates, and Rawhide | podman: in CI now |
| 162.0 | Debian experimental | podman |
| 153.9.0 ESR, the latest ESR | Debian unstable (testing has 153.7.0) | podman |
| 140.12.0 ESR, the one before | Debian 13, stable | podman |
| 163.0 beta | the snap's `latest/beta` channel | GitHub's Ubuntu runner: in CI now |
| 162.0, 153.9.0 ESR | Flathub, `org.mozilla.thunderbird` and `…_esr` | GitHub's Ubuntu runner: in CI now |
| 153.9.0 ESR | the snap's `esr/stable` channel | GitHub's Ubuntu runner: in CI now |

So Debian brings the ESR from a distro's own repo, and Mozilla's tarballs aren't needed. It is also a
second packager, with its own default preferences: what its search setting starts as is not known yet, and
`first_start_spec` assumes "on" anywhere but Fedora.

## First step

A `debian:testing` job in CI running `rake live`, then `debian:stable`. `rake live` includes a
small mailbox, whose dovecot 2.4 configuration an older dovecot won't take.

## Open

- `Q_support_window`: the latest and the latest ESR only, or the ESR before it too? Mozilla ships two for a
  while, but Debian stable is still on 140, so its users are.
- `Q_nightly`: every push tests what Fedora has. A nightly run on Rawhide, or on the beta, would find the
  next surprise before a user does. Who reads a red nightly?
- `Q_calendar_schema`: 163.0b4's calendar has schema 24, where 162.0 has 23. An empty one reads fine; what
  changed isn't known.
- `Q_changed_meaning`: a missing column raises `UnsupportedSchema`, but one that kept its name and changed
  its meaning, say a date in milliseconds, is read wrong in silence. Only a test with real mail and events
  on that version finds it.
- `Q_images`: Debian unstable changes daily, so a red run may be Debian's fault. Pin images by date?
