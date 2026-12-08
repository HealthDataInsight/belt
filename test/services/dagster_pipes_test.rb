require 'test_helper'

class DagsterPipesTest < ActiveSupport::TestCase
  teardown do
    ENV.delete('DAGSTER_PIPES_CONTEXT')
    ENV.delete('DAGSTER_PIPES_MESSAGES')
  end

  test '.run yields nil and skips the protocol when not launched under Dagster Pipes' do
    yielded = :not_called
    DagsterPipes.run { |pipes| yielded = pipes }

    assert_nil yielded
  end

  test 'reports opened, a materialization and closed to a file channel' do
    Tempfile.create('messages') do |messages_file|
      set_pipes_env(asset_keys: ['landing/sim_sact_regimen'], messages: { 'path' => messages_file.path })

      DagsterPipes.run { |pipes| pipes.report_asset_materialization('row_count' => 2) }

      methods = read_messages(messages_file.path).map { |message| message['method'] }
      assert_equal %w[opened report_asset_materialization closed], methods

      materialization = read_messages(messages_file.path)[1]['params']
      assert_equal 'landing/sim_sact_regimen', materialization['asset_key']
      assert_equal({ 'type' => '__infer__', 'raw_value' => 2 }, materialization['metadata']['row_count'])
    end
  end

  test 'reports a structured exception, without its message, in the closed message and re-raises' do
    Tempfile.create('messages') do |messages_file|
      set_pipes_env(asset_keys: ['landing/sim_sact_regimen'], messages: { 'path' => messages_file.path })

      error = assert_raises(RuntimeError) do
        DagsterPipes.run { raise 'boom' }
      end
      assert_equal 'boom', error.message

      closed = read_messages(messages_file.path).last
      assert_equal 'closed', closed['method']
      assert_match(/\ARuntimeError at .*dagster_pipes_test\.rb:\d+.* \(message redacted: it can contain source data\)\z/,
                   closed['params']['exception']['message'])
      assert_equal 'RuntimeError', closed['params']['exception']['name']
      assert_not_empty closed['params']['exception']['stack']
    end
  end

  private

  def set_pipes_env(asset_keys:, messages:)
    ENV['DAGSTER_PIPES_CONTEXT'] = encode_param({ 'data' => { 'asset_keys' => asset_keys } })
    ENV['DAGSTER_PIPES_MESSAGES'] = encode_param(messages)
  end

  def encode_param(value)
    Base64.strict_encode64(Zlib::Deflate.deflate(value.to_json))
  end

  def read_messages(path)
    File.readlines(path).map { |line| JSON.parse(line) }
  end
end
