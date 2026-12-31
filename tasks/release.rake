# frozen_string_literal: true

namespace :release do
  # Not a part of `check`: between releases, VERSION is the last one's, tagged already.
  desc 'Verify that VERSION has a dated CHANGELOG entry and no tag yet'
  task :guard_version do
    version = Bundler::GemHelper.gemspec.version.to_s
    unless File.read('CHANGELOG.md', encoding: Encoding::UTF_8)
               .match?(/^## \[#{Regexp.escape(version)}\] - \d{4}-\d{2}-\d{2}$/)
      abort "CHANGELOG.md has no '## [#{version}] - <YYYY-MM-DD>' heading"
    end

    # Bundler would skip the tagging without a word, and fail only at the `gem push`.
    tagged = system('git', 'rev-parse', '-q', '--verify', "refs/tags/v#{version}", out: File::NULL)
    abort "v#{version} is tagged already: bump VERSION" if tagged
  end
end

# These run before `rake release` tags or pushes anything. A signature file that `check` rewrites
# leaves the tree dirty, which guard_clean itself then refuses.
task 'release:guard_clean' => %w[release:guard_version check]
