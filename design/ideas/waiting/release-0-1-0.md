**Waits for `api-returns-data.md`.**

# Release 0.1.0

pikuri-thunderbird depends on `thunderbird_desktop ~> 0.1` and takes it from this repo's master, so pikuri's
next release waits for this one.

- **After the API, not before.** Releasing the hashes would break every caller once more, a version later.
- **The name** was free on RubyGems on 2026-12-30.
- **Needed:** a `CHANGELOG.md`; `rake release` guarded by the full check, as tuile's is; the README's "Not
  released yet" gone and `gem install` in.
- **Then** pikuri and Puri take the released gem. Both use the classes by name.

Open: `Q_version_pin`: pikuri's gems release in lockstep, this one doesn't. Lean: pikuri says `~> 0.x`, so a fix
here reaches users without a pikuri release, the point of the split; a breaking change then bumps the minor.
