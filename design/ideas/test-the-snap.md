# Test Ubuntu's snap again, without a dev VM

The snap was the only tested Thunderbird for months, by hand on pikuri's Ubuntu VM. Since Fedora became the
base nothing tests it, and it is the odd one: its own profile root, a private `/tmp`, no access to hidden
folders of the home, a launcher that links its root to an existing `~/.thunderbird`, and one that forces
Wayland (`design/thunderbird.md`).

- **Where:** snaps need systemd and squashfs mounts, so no podman. GitHub's Ubuntu runner is a VM with snapd:
  `snap install thunderbird`, then `rake live`. Else a throwaway Ubuntu VM on the developer's machine.
- **A throwaway home may not do.** snapd derives `~/snap` from the user, and may ignore `$HOME`. On a CI
  runner the real home is throwaway anyway; on a developer's machine `rake live` must refuse the snap. Its
  stand-in check doesn't catch this, as the stand-in isn't a snap.
- **What to check:** the root that is found, the search setting, and above all that an `.ics` and an `.eml`
  from `Outbox` open.
- **Channels:** `stable` is 162.0, `esr/stable` 153.9.0, `beta` 163.0b4 (2026-12-30), so one job covers three
  versions.

Open: `Q_moved_root`: does a new snap keep its profile in `~/snap/thunderbird/common/.thunderbird`, now that
Thunderbird prefers the XDG folder? Not tried.
