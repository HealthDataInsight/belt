require 'test_helper'

class ProductionDatabaseTest < ActiveSupport::TestCase
  # The Docker entrypoint runs db:prepare in production before the server starts; the SQLite adapter
  # aborts it when no database file is configured.
  test 'production configures a database file' do
    config = ActiveRecord::Base.configurations.configs_for(env_name: 'production').sole

    assert_equal 'storage/production.sqlite3', config.database
  end
end
