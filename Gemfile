source 'https://rubygems.org'

# Bundle edge Rails instead: gem "rails", github: "rails/rails", branch: "main"
gem 'rails', '~> 8.1.4', '>= 8.1.4.1'
# The modern asset pipeline for Rails [https://github.com/rails/propshaft]
gem 'propshaft'
# Use the Puma web server [https://github.com/puma/puma]
gem 'puma', '>= 5.0'
# Use JavaScript with ESM import maps [https://github.com/rails/importmap-rails]
gem 'importmap-rails'
# Hotwire's SPA-like page accelerator [https://turbo.hotwired.dev]
gem 'turbo-rails'
# Hotwire's modest JavaScript framework [https://stimulus.hotwired.dev]
gem 'stimulus-rails'
# Compiles the Sass wrapper design_system-hdi ships around its precompiled CSS
gem 'dartsass-rails'

# NHS Digital ETL mapping/transform engine [https://github.com/NHSDigital/ndr_import]
# 11.7 adds the virtual :filename column
gem 'ndr_import', '~> 11.8'
# Pulled in by ndr_import; pinned as a floor for the 5.12.0 security fix
gem 'ndr_support', '>= 5.12.0'

# Writes Parquet for bin/import FORMAT=parquet (precompiled Rust extension, no system libs)
gem 'parquet', '~> 0.9'

# Health Data Insight's Rails design system engine (branded adapter for design_system)
gem 'design_system-hdi', github: 'HealthDataInsight/design_system-hdi',
                         ref: 'e9d7907a49afe00ab3db674f7c31dd1af1bed0d3'

# Use Active Model has_secure_password [https://guides.rubyonrails.org/active_model_basics.html#securepassword]
# gem "bcrypt", "~> 3.1.7"

# Windows does not include zoneinfo files, so bundle the tzinfo-data gem
gem 'tzinfo-data', platforms: %i[windows jruby]

# Reduces boot times through caching; required in config/boot.rb
gem 'bootsnap', require: false

# Add HTTP asset caching/compression and X-Sendfile acceleration to Puma [https://github.com/basecamp/thruster/]
gem 'thruster', require: false

group :development, :test do
  # See https://guides.rubyonrails.org/debugging_rails_applications.html#debugging-with-the-debug-gem
  gem 'debug', platforms: %i[mri windows], require: 'debug/prelude'

  # Audits gems for known security defects (use config/bundler-audit.yml to ignore issues)
  gem 'bundler-audit', require: false

  # Static analysis for security vulnerabilities [https://brakemanscanner.org/]
  gem 'brakeman', require: false

  gem 'ndr_dev_support', '~> 7.4'

  # Omakase Ruby styling [https://github.com/rails/rubocop-rails-omakase/]
  gem 'rubocop-rails-omakase', require: false
end

group :development do
  # Use console on exceptions pages [https://github.com/rails/web-console]
  gem 'web-console'
end

group :test do
  # Validates OpenLineage events against the published schemas [https://github.com/davishmcclurg/json_schemer]
  gem 'json_schemer', require: false
end
