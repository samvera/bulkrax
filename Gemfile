# frozen_string_literal: true

source 'https://rubygems.org'

# Declare your gem's dependencies in bulkrax.gemspec.
# Bundler will treat runtime dependencies like base dependencies, and
# development dependencies will be added by default to the :development group.
gemspec

# Declare any dependencies that are still in development here instead of in
# your gemspec. These might include edge Rails or gems from your path or
# Git. Remember to move these dependencies to your gemspec before releasing
# your gem to rubygems.org.

gem 'blacklight', '< 7.43' # 7.43.0 needs Rails 7.0+ and Ruby 3.0+ despite its gemspec
gem 'bootstrap-sass', '~> 3.4.1'
gem 'coderay'
gem 'concurrent-ruby', '1.3.4'
gem 'factory_bot_rails'
gem 'ssrf_filter', '~> 1.6'

# Bulkrax supports Hyrax 2.3 through 5.2 only.
gem 'hyrax', ENV['HYRAX_VERSION'] || '~> 5.0' unless ENV['BULKRAX_WITH_HYRAX'] == 'false'
gem 'json', '< 3.0' # Legacy Rails passes quirks_mode, which JSON 3.0 dropped.

gem 'oai'
gem 'pg'
rails_requirement = ENV['RAILS_GEM_VERSION'] || '~> 7.2'
gem 'rails', rails_requirement
# Rails 8 needs sqlite3 2.x, which Rails 7.0 rejects. Bundler resolves Rails after this
# runs, so a requirement that allows Rails 8 gets the newer sqlite3.
rails_versions = Gem::Requirement.new(rails_requirement)
rails8 = rails_versions.satisfied_by?(Gem::Version.new('8.0')) ||
         rails_versions.requirements.map(&:last).min >= Gem::Version.new('8')
gem 'rsolr', '>= 1.0'
gem 'rspec-rails'
gem 'twitter-typeahead-rails', '0.11.1.pre.corejavascript'

group :development, :test do
  # To use a debugger
  gem 'byebug'
  gem 'database_cleaner'
  gem 'i18n-tasks'
  gem 'pry-byebug'
  gem 'solargraph'
  gem 'solr_wrapper', '>= 0.3'
  gem 'sqlite3', rails8 ? '~> 2.1' : '~> 1.4'
end

group :test do
  gem 'rails-controller-testing'
  gem 'webmock'
end

group :lint do
  gem 'bixby'
  gem 'rubocop-factory_bot', require: false
end
