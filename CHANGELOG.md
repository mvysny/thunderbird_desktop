<!-- One line per change that a user of the gem notices: `Add` / `Fix` / `**Breaking:**`, the symbol, what
     changed; a breaking one also says how to migrate. -->

## [Unreleased]

## [0.1.0] - 2026-12-31

The first release: work with the Thunderbird on your computer from Ruby. The
[README](https://github.com/mvysny/thunderbird_desktop/blob/v0.1.0/README.md) is a tour of it.

- Add `ThunderbirdDesktop.open`, a `Reader` of Thunderbird's own files: `mail` searches and reads the mail, its attachments and forwarded mails; `contacts` finds people in the address books and the mail; `calendar` searches and reads events, recurring ones too.
- Add `Drafts`, which opens a new mail, a reply or an event in Thunderbird for the user to review; nothing is sent or added by the gem.
- Add `Profile.discover`, which finds the profile of a distro's Thunderbird, Ubuntu's snap or Flathub's Flatpak.
- Add `Testing::FakeProfile` and `Testing::FakeDrafts`, to test your own program without a Thunderbird.
