# frozen_string_literal: true

require 'bundler/gem_tasks'
require 'rspec/core/rake_task'
require 'rubocop/rake_task'

Dir.glob('tasks/*.rake').each { |r| load r }

desc 'Specs on fixtures; needs no Thunderbird'
RSpec::Core::RakeTask.new(:spec) { |t| t.pattern = 'spec/thunderbird_desktop/**/*_spec.rb' }

desc "Specs against this machine's own Thunderbird, headless, in a throwaway home"
RSpec::Core::RakeTask.new(:live) { |t| t.pattern = 'spec/live/**/*_spec.rb' }

RuboCop::RakeTask.new

desc 'Full check: specs, rubocop, the sord signatures, then the doc-layer tripwires'
task check: %i[spec rubocop sig design_tripwires]

task default: :check
