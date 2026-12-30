# frozen_string_literal: true

# Types are written once, as YARD tags in lib/; sord compiles them into
# sig/thunderbird_desktop.rbs, which is committed and shipped in the gem but never edited by hand.
# `rake check` runs `sig`, and CI fails when the regenerated file differs from the committed one.

SIG_FILE = 'sig/thunderbird_desktop.rbs'

# sord sees only this project, so it warns "wasn't able to be resolved to a constant" for every
# SQLite3:: / Mail:: / stdlib name and writes it through unchanged. A warning passes only when Ruby,
# with the gem loaded, resolves the name from the top level.
#
# @param line [String] one line of sord's output, ANSI-stripped
# @return [Boolean] true for an unresolved-constant warning about a name Ruby knows
def sig_outside_constant?(line)
  name = line[/\) \S+: (\S+) wasn't able to be resolved to a constant in this project$/, 1]
  return false unless name

  $LOAD_PATH.unshift File.expand_path('../lib', __dir__)
  require 'thunderbird_desktop'
  Object.const_defined?(name)
end

namespace :sig do
  desc "Regenerate #{SIG_FILE} from the YARD tags via sord; fails on any sord warning"
  task :generate do
    require 'English'
    rm_rf '.yardoc'
    mkdir_p 'sig'
    out = `bundle exec sord gen #{SIG_FILE} --rbs --regenerate --no-sord-comments 2>&1`
          .gsub(/\e\[[0-9;]*m/, '')
    print out
    raise 'sord exited non-zero' unless $CHILD_STATUS.success?

    # Per-object lines only: the closing "There were N important warnings" repeats them.
    offenders = out.lines.grep(/^\[(OMIT|INFER|WARN|ERROR)\s*\] \(/).reject { |l| sig_outside_constant?(l) } +
                out.lines.grep(/^Parlour warning/)
    raise "sord emitted #{offenders.size} warning(s):\n#{offenders.join}" unless offenders.empty?
  end

  desc "Validate #{SIG_FILE}; the gems it names ship no signatures, so sig_stubs/ declares their classes"
  task :validate do
    sh 'bundle exec rbs -r logger -r date -I sig -I tasks/sig_stubs validate'
  end
end

desc "Regenerate and validate #{SIG_FILE}"
task sig: %w[sig:generate sig:validate]
