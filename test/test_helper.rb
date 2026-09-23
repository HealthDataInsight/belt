ENV['RAILS_ENV'] ||= 'test'
require_relative '../config/environment'
require 'rails/test_help'

module ActiveSupport
  class TestCase
    # ponytail: no parallelize -- the whole suite runs in well under a second, and once it passed
    # Rails' 50-test threshold the forked workers hung on this database-less app. Reinstate
    # (with a working parallel DB setup) if the suite ever gets slow.

    # Setup all fixtures in test/fixtures/*.yml for all tests in alphabetical order.
    fixtures :all

    # Add more helper methods to be used by all tests here...
  end
end
