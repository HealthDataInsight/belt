require 'base64'
require 'zlib'

# Minimal hand-written client for Dagster's Pipes wire protocol: newline-delimited JSON messages
# written to whichever channel DAGSTER_PIPES_MESSAGES names (a file, or stdout/stderr), read back
# by a Pipes-aware orchestrator such as dagster-docker's PipesDockerClient. There's no Ruby client
# for the protocol upstream, so import:run speaks just enough of it by hand: the open/close
# handshake, and a single asset materialization report carrying row_count metadata -- or, on
# failure, a structured exception -- rather than the run only being visible as captured logs.
#
# Protocol: https://docs.dagster.io/guides/build/external-pipelines/dagster-pipes-details-and-customization
class DagsterPipes
  PROTOCOL_VERSION = '0.1'.freeze

  # Runs the block, reporting the metadata it returns (eg row_count) as the asset's materialization,
  # or its exception, if any, before re-raising it. Just runs it if not launched under Dagster Pipes.
  def self.run
    return yield unless ENV['DAGSTER_PIPES_CONTEXT']

    pipes = new
    pipes.write('opened', 'extras' => {})
    begin
      metadata = yield
    rescue StandardError => e
      pipes.write('closed', 'exception' => pipes.send(:exception_payload, e))
      raise
    end
    pipes.report_asset_materialization(metadata)
    pipes.write('closed', {})
    metadata
  end

  # ndr_import puts source cell values in some messages (eg Mapper's "invalid date value \"1970-13-45\""),
  # so only the exception class and where it was raised (a code location, never data) leave the process.
  def self.redacted_message(error)
    location = " at #{error.backtrace.first}" if error.backtrace
    "#{error.class.name}#{location} (message redacted: it can contain source data)"
  end

  def initialize
    @messages = decode_param(ENV.fetch('DAGSTER_PIPES_MESSAGES'))
  end

  # Reports the mapping's single target asset as materialized, with METADATA (eg row_count)
  # attached.
  def report_asset_materialization(metadata)
    write('report_asset_materialization', 'asset_key' => asset_key, 'data_version' => nil,
                                          'metadata' => metadata.transform_values do |value|
                                            { 'type' => '__infer__', 'raw_value' => value }
                                          end)
  end

  def write(method, params)
    message = { '__dagster_pipes_version' => PROTOCOL_VERSION, 'method' => method, 'params' => params }.to_json

    if @messages['path']
      File.open(@messages['path'], 'a') { |f| f.puts(message) }
    else
      (@messages['stdio'] == 'stderr' ? $stderr : $stdout).puts(message)
    end
  end

  private

  # The single asset key in scope for this run -- ndr_import's own row-level errors already abort
  # the whole run (see import:run), so, unlike Dagster's own SDKs, this never needs to fan out to
  # more than one asset.
  def asset_key
    asset_keys = context['asset_keys']
    raise "DagsterPipes: expected exactly one asset in scope, got #{asset_keys.inspect}" unless asset_keys&.length == 1

    asset_keys.first
  end

  def context
    @context ||= begin
      params = decode_param(ENV.fetch('DAGSTER_PIPES_CONTEXT'))
      params['path'] ? JSON.parse(File.read(params['path'])) : params.fetch('data')
    end
  end

  def exception_payload(error)
    { 'message' => self.class.redacted_message(error), 'stack' => error.backtrace || [], 'name' => error.class.name,
      'cause' => nil, 'context' => nil }
  end

  def decode_param(raw)
    JSON.parse(Zlib::Inflate.inflate(Base64.decode64(raw)))
  end
end
