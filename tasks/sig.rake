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

  sig_load_gem
  Object.const_defined?(name)
end

# @return [void]
def sig_load_gem
  $LOAD_PATH.unshift File.expand_path('../lib', __dir__)
  require 'thunderbird_desktop'
end

# What sord can't express, put into its output:
#
#   class Identity                        # class Identity < ::Data
#     attr_reader email: String           #   def self.new: (email: String) -> instance
#                                         #               | (String email) -> instance
#                                         #   …
#   def with_dbs: () ?{ … } -> Object     # def with_dbs: () { … } -> Object
#
# YARD makes a +Data.define(…)+ superclass a bare +Data+ (0.9.45 dropped it), and sord writes every
# block as optional, while each of this gem's methods that takes one needs it.
#
# @param rbs [String] sord's output.
# @return [String]
# @raise [RuntimeError] when a +Data+ member has no reader, so no type.
def sig_complete(rbs)
  sig_load_gem
  rbs = rbs.gsub(') ?{ ', ') { ')
  _, _, decls = RBS::Parser.parse_signature(rbs)
  # From the end, so that an insertion leaves the earlier positions as they were.
  sig_data_classes(decls).sort_by { |decl, _| -decl.location[:name].end_pos }.each do |decl, klass|
    name_end = decl.location[:name].end_pos
    rbs[name_end...(decl.super_class&.location&.end_pos || name_end)] = sig_data_header(decl, klass)
  end
  rbs
end

# @param decls [Array<RBS::AST::Declarations::Base>]
# @param scope [Module] what the declarations are nested in.
# @return [Array<Array(RBS::AST::Declarations::Class, Class)>] the value classes, at any depth.
def sig_data_classes(decls, scope = Object)
  decls.grep(RBS::AST::Declarations::Class).concat(decls.grep(RBS::AST::Declarations::Module)).flat_map do |decl|
    const = scope.const_get(decl.name.name)
    nested = sig_data_classes(decl.members, const)
    const.is_a?(Class) && const < Data ? [[decl, const], *nested] : nested
  end
end

# @param decl [RBS::AST::Declarations::Class]
# @param klass [Class] the same class, loaded.
# @return [String] what follows the class's name: its superclass, constructors and +members+.
def sig_data_header(decl, klass)
  types = decl.members.grep(RBS::AST::Members::AttrReader).to_h { |m| [m.name, m.type.to_s] }
  untyped = klass.members - types.keys
  raise "#{klass}: no @!attribute tag for #{untyped.join(', ')}" unless untyped.empty?

  types = types.slice(*klass.members)
  indent = ' ' * (decl.location.start_column + 2)
  [' < ::Data',
   "#{indent}def self.new: (#{types.map { |name, type| "#{name}: #{type}" }.join(', ')}) -> instance",
   "#{indent}            | (#{types.map { |name, type| "#{type} #{name}" }.join(', ')}) -> instance",
   "#{indent}alias self.[] self.new",
   "#{indent}def self.members: () -> ::Array[Symbol]\n"].join("\n")
end

namespace :sig do
  desc "Regenerate #{SIG_FILE} from the YARD tags via sord; fails on any sord warning"
  task :generate do
    require 'English'
    require 'rbs'
    rm_rf '.yardoc'
    mkdir_p 'sig'
    # Without a locale (a container, cron) Ruby reads files as US-ASCII, and sord dies on the first "—".
    out = `RUBYOPT="$RUBYOPT -EUTF-8" bundle exec sord gen #{SIG_FILE} --rbs --regenerate --no-sord-comments 2>&1`
          .force_encoding(Encoding::UTF_8).gsub(/\e\[[0-9;]*m/, '')
    print out
    raise 'sord exited non-zero' unless $CHILD_STATUS.success?

    # Per-object lines only: the closing "There were N important warnings" repeats them.
    offenders = out.lines.grep(/^\[(OMIT|INFER|WARN|ERROR)\s*\] \(/).reject { |l| sig_outside_constant?(l) } +
                out.lines.grep(/^Parlour warning/)
    raise "sord emitted #{offenders.size} warning(s):\n#{offenders.join}" unless offenders.empty?

    File.write(SIG_FILE, sig_complete(File.read(SIG_FILE, encoding: Encoding::UTF_8)))
  end

  desc "Validate #{SIG_FILE}; the gems it names ship no signatures, so sig_stubs/ declares their classes"
  task :validate do
    sh 'bundle exec rbs -r logger -r date -I sig -I tasks/sig_stubs validate'
  end
end

desc "Regenerate and validate #{SIG_FILE}"
task sig: %w[sig:generate sig:validate]
