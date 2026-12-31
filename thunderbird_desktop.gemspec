# frozen_string_literal: true

require_relative 'lib/thunderbird_desktop/version'

Gem::Specification.new do |spec|
  spec.name        = 'thunderbird_desktop'
  spec.version     = ThunderbirdDesktop::VERSION
  spec.authors     = ['Martin Vysny']
  spec.email       = ['martin@vysny.me']

  spec.summary     = "Search and read the local Thunderbird's mail, contacts and calendars, and open drafts in it."
  spec.description = <<~DESC
    Works with the Thunderbird on this computer, through its own files: finds
    its profile, searches and reads its mail, contacts and calendars from a
    snapshot, and opens a new mail, a reply or an event in it for the user to
    review. It never touches the network, never sends or imports anything
    itself, and never changes Thunderbird's own data.
  DESC

  spec.homepage = 'https://github.com/mvysny/thunderbird_desktop'
  spec.license  = 'MIT'

  spec.required_ruby_version = '>= 3.3'

  spec.metadata = {
    'source_code_uri' => spec.homepage,
    'bug_tracker_uri' => "#{spec.homepage}/issues",
    'changelog_uri' => "#{spec.homepage}/blob/master/CHANGELOG.md",
    'rubygems_mfa_required' => 'true'
  }

  spec.files = Dir['lib/**/*.rb', 'sig/**/*.rbs', 'LICENSE*', 'README.md', 'CHANGELOG.md', 'design/thunderbird.md']
  spec.require_paths = ['lib']

  spec.add_dependency 'zeitwerk', '~> 2.7'

  # Not always there with Ruby: Fedora packages json apart, and from 4.0 on
  # Bundler hides logger unless a gem names it.
  spec.add_dependency 'json', '~> 3.3'
  spec.add_dependency 'logger', '~> 1.6'

  # Gloda and the calendar stores are SQLite. The gem's SQLite has FTS5, which
  # the mail index needs; Gloda's own fts3 table, behind Thunderbird's
  # mozporter tokenizer, it can't open.
  spec.add_dependency 'sqlite3', '~> 2.9'

  # Parses a stored message and writes a reply's draft. `require 'mail'` loads
  # Net::SMTP, but nothing here calls Mail#deliver or delivery_method.
  spec.add_dependency 'mail', '~> 2.9'

  # A file's type by its name, for a picture sent as application/octet-stream.
  # The mail gem brings it anyway.
  spec.add_dependency 'mini_mime', '~> 1.1'

  # Expands a recurring event's RRULE into its dates within a search window.
  # 0.17.0 audited: no network, IPC, eval or file writes; it has no loop
  # guard of its own, so Recurrence bounds what it expands.
  spec.add_dependency 'ice_cube', '~> 0.17'

  # The event's Olson zone, so a 10:00 Helsinki weekly stays 10:00 across
  # DST. Reads the system's /usr/share/zoneinfo; no tzinfo-data needed.
  spec.add_dependency 'tzinfo', '~> 2.0'
end
