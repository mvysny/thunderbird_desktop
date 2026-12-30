# frozen_string_literal: true

require 'bundler/gem_tasks'
require 'open3'
require 'rspec/core/rake_task'
require 'rubocop/rake_task'

Dir.glob('tasks/*.rake').each { |r| load r }

desc 'Specs on fixtures; needs no Thunderbird'
RSpec::Core::RakeTask.new(:spec) { |t| t.pattern = 'spec/thunderbird_desktop/**/*_spec.rb' }

desc "Specs against this machine's own Thunderbird, headless, in a throwaway home"
RSpec::Core::RakeTask.new(:live) { |t| t.pattern = 'spec/live/**/*_spec.rb' }

desc "The live specs against Flathub's Thunderbirds, the latest and the latest ESR"
task 'live:flatpak' do
  runs = %w[org.mozilla.thunderbird org.mozilla.thunderbird_esr].to_h do |id|
    [id, Thread.new { Open3.capture2e({ 'THUNDERBIRD_FLATPAK' => id }, 'bundle', 'exec', 'rake', 'live') }]
  end
  failed = runs.reject do |id, run|
    out, status = run.value
    puts "== #{id}", out
    status.success?
  end
  abort "Failed: #{failed.keys.join(', ')}" if failed.any?
end

RuboCop::RakeTask.new

desc 'Full check: specs, rubocop, the sord signatures, then the doc-layer tripwires'
task check: %i[spec rubocop sig design_tripwires]

task default: :check
