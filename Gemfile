# frozen_string_literal: true

source 'https://rubygems.org'

gemspec

# Types are written once, as YARD tags; sord compiles them into the committed
# sig/thunderbird_desktop.rbs, and `rake sig` fails on any tag sord cannot type.
group :development do
  gem 'rubocop', '~> 1.92', require: false
  gem 'sord', '~> 7.1', require: false

  # rubocop's parser. sord reads every bundled gem's rbi/, and parlour 9.1.2 (the latest, under
  # sord 7.1) can't parse prism 2's ("node after a sig must be a method definition").
  gem 'prism', '< 2', require: false
end

group :development, :test do
  gem 'minitest', '~> 6.0'
  gem 'rake', '~> 13.0'
  gem 'rspec-core', '~> 3.13'
  gem 'yard', '~> 0.9.45', require: false
end
