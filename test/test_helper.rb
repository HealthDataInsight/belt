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

    # A Patient plus two instances of Test ("Test#1", "Test#2"), for the preview and import:run tests.
    MULTI_KLASS_MAPPING = {
      'header_lines' => 1,
      'columns' => [
        { 'column' => 'NHS', 'klass' => %w[Patient Test#1 Test#2], 'mappings' => [{ 'field' => 'nhsnumber' }] },
        { 'column' => 'Name', 'klass' => 'Patient', 'mappings' => [{ 'field' => 'name' }] },
        { 'column' => 'Test1', 'klass' => 'Test#1', 'mappings' => [{ 'field' => 'result' }] },
        { 'column' => 'Test2', 'klass' => 'Test#2', 'mappings' => [{ 'field' => 'result' }] }
      ]
    }.freeze
  end
end
