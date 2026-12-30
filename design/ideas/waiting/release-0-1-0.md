**Can start: the API it waited for is there since 2026-12-30.**

# Release 0.1.0

pikuri-thunderbird depends on `thunderbird_desktop ~> 0.1` and takes it from this repo's master, so pikuri's
next release waits for this one. The steps: [`CONTRIBUTING.md`](../../../CONTRIBUTING.md) § "Releasing".

- **The name** was free on RubyGems on 2026-12-30.
- **Needed:** a `CHANGELOG.md`; `rake release` guarded by the full check, as tuile's is; the README's "Not
  released yet" gone and `gem install` in.
- **Then** pikuri and Puri take the released gem. Both use the classes by name.

Open: `Q_version_pin`: pikuri's gems release in lockstep, this one doesn't. Lean: pikuri says `~> 0.x`, so a fix
here reaches users without a pikuri release, the point of the split; a breaking change then bumps the minor.
