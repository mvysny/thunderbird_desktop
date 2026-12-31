# Contributing

## Developing

On Fedora, the base for development and CI:

```sh
sudo dnf install thunderbird dovecot xorg-x11-server-Xvfb util-linux procps-ng git tzdata ruby ruby-devel rubygem-bundler gcc make redhat-rpm-config
bundle config set --local path vendor/bundle
bundle install
```

| Packages | What for |
|---|---|
| `thunderbird` | the live specs start it, headless, in a throwaway home |
| `dovecot` | the IMAP server Thunderbird downloads the live specs' mail from; the specs start their own, so its system service can stay off |
| `xorg-x11-server-Xvfb` | `Xvfb`, a display in memory, for the specs that will open drafts in a running Thunderbird ([to come](design/ideas/real-mailbox-later-cases.md)); nothing uses it yet |
| `util-linux` | `setsid`, which starts Thunderbird detached |
| `procps-ng` | `ps`, with which a spec checks that Thunderbird is detached |
| `git` | the check of the docs |
| `tzdata` | the time zones of calendar events |
| `ruby`, `ruby-devel`, `rubygem-bundler`, `gcc`, `make`, `redhat-rpm-config` | Ruby 3.3 or newer, and building the gems that have C code |

```sh
bundle exec rake        # specs on fixtures, rubocop, the signatures and the check of the docs; needs neither Thunderbird nor dovecot
bundle exec rake live   # against the installed Thunderbird
```

`rake` also rewrites `sig/thunderbird_desktop.rbs` from the YARD tags: commit it with the change, or CI fails.

`rake live` stops and fails if `thunderbird`, `dovecot` or `setsid` is missing, and says what to install.
It also refuses to run as root, as dovecot does. Marionette, for driving Thunderbird from a test, is part
of `thunderbird`.

### On Ubuntu's snap

CI runs the live specs on the snap too, from its default channel, `latest/stable`. To try something on it by hand, take a
throwaway Ubuntu VM, never your own Ubuntu: the snap uses the real home whatever `HOME` says, so the specs
would open your profile, and delete it. They refuse to run on a snap unless `CI` is set, and when the home
holds Thunderbird data already. In the VM (tried on Ubuntu 26.04, 2026-12-30, with 3 GB of memory):

```sh
sudo snap install thunderbird        # or --channel=esr/stable, or --channel=latest/beta
sudo apt install ruby-dev ruby-bundler build-essential git dovecot-imapd
bundle config set --local path vendor/bundle && bundle install
CI=1 bundle exec rake live
```

`sudo snap refresh thunderbird --channel=…` switches the channel.

### On the Flatpak

CI runs the live specs on Flathub's two Thunderbirds too, the latest and the latest ESR. Here they are safe
beside your own Thunderbird, a Flatpak included: a Flatpak follows `HOME`, so it gets a throwaway one, as
Fedora's package does. Once, about 2 GB on disk with the runtime they share:

```sh
sudo dnf install flatpak dovecot        # Ubuntu: sudo apt install flatpak dovecot-imapd
flatpak remote-add --user --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo
flatpak install --user flathub org.mozilla.thunderbird org.mozilla.thunderbird_esr
```

```sh
bundle exec rake live:flatpak                                        # both, at the same time
THUNDERBIRD_FLATPAK=org.mozilla.thunderbird_esr bundle exec rake live   # one
```

`flatpak update --user` gets the newest, which is what CI tests. Tried on Fedora 45, and on Ubuntu 26.04 with
3 GB of memory (2026-12-30).

## Releasing

`0.2.0` stands for the new version. Before 1.0, a breaking change bumps the minor version, anything else the patch.

1. **Master is green:** `bundle exec rake` and `bundle exec rake live` pass here, and CI passes on the
   commit you are about to release.
2. **README is current:** "Try it" shows the main happy path and the new version, "Tested with" the versions tested.
3. **Bump the version** in `lib/thunderbird_desktop/version.rb`.
4. **`bundle install`**, so `Gemfile.lock` records the new version: CI installs from the lockfile frozen
   and fails on a stale one.
5. **`CHANGELOG.md`:** rename `## [Unreleased]` to `## [0.2.0] - <YYYY-MM-DD>` and open a fresh, empty
   `## [Unreleased]` above it.
6. **Commit** it all: `Release 0.2.0`.
7. **`bundle exec rake release`** builds `pkg/thunderbird_desktop-0.2.0.gem`, checks the version and its
   CHANGELOG heading, runs `rake` once more, tags `v0.2.0`, pushes the commit and the tag, and pushes the gem
   to rubygems.org. It refuses a dirty tree, and asks for an OTP (the gemspec sets `rubygems_mfa_required`).

   On a new machine, `gem signin` first, in your own terminal: answer **y** to `push_rubygem` (it defaults
   to No) and leave the gem scope blank, or the push fails with "This API key cannot perform the specified
   action on this gem". Git is pushed before the gem, so after such a failure fix the key (`gem signout`,
   `gem signin`) and finish with `gem push pkg/thunderbird_desktop-0.2.0.gem`.
8. **GitHub release**, its notes the version's CHANGELOG lines copied by hand:

   ```sh
   gh release create v0.2.0 --verify-tag --title 0.2.0 --notes "<the 0.2.0 CHANGELOG lines>"
   ```

9. **Verify:** https://rubygems.org/gems/thunderbird_desktop lists the version;
   `gem install thunderbird_desktop` works in a clean shell;
   https://rubydoc.info/gems/thunderbird_desktop renders the new yardoc (it picks new versions up on its own).
