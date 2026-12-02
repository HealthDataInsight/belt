ENV['RAILS_ENV'] ||= 'test'
require_relative '../config/environment'
require 'rails/test_help'

module ActiveSupport
  class TestCase
    # ponytail: no parallelize -- the whole suite runs in well under a second, and once it passed
    # Rails' 50-test threshold the forked workers hung on this database-less app. Reinstate
    # if the suite ever gets slow.

    # ndr_support requires active_record, so rails/test_help mixes in ActiveRecord::TestFixtures even
    # though the app has no database. Skip fixture setup, which would otherwise demand a connection.
    def setup_fixtures(*) = nil
    def teardown_fixtures = nil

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
