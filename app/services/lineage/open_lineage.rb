require 'net/http'

module Lineage
  # Minimal hand-written OpenLineage client, same idea as DagsterPipes: there's no Ruby client
  # upstream, so import:run builds just the events it needs and POSTs them to OPENLINEAGE_URL's
  # /api/v1/lineage endpoint (e.g. Marquez). The output datasets carry Lineage::Fields' column-level
  # lineage, worked out from the mapping alone.
  #
  # Spec: https://openlineage.io/docs/spec/object-model
  class OpenLineage
    PRODUCER = 'https://github.com/HealthDataInsight/belt'.freeze
    SPEC = 'https://openlineage.io/spec'.freeze
    RUN_EVENT_SCHEMA = "#{SPEC}/2-0-2/OpenLineage.json#/$defs/RunEvent".freeze
    SCHEMA_FACET = "#{SPEC}/facets/1-2-0/SchemaDatasetFacet.json#/$defs/SchemaDatasetFacet".freeze
    COLUMN_LINEAGE_FACET = "#{SPEC}/facets/1-2-0/ColumnLineageDatasetFacet.json#/$defs/ColumnLineageDatasetFacet".freeze
    DATASOURCE_FACET = "#{SPEC}/facets/1-0-1/DatasourceDatasetFacet.json#/$defs/DatasourceDatasetFacet".freeze
    ERROR_FACET = "#{SPEC}/facets/1-0-1/ErrorMessageRunFacet.json#/$defs/ErrorMessageRunFacet".freeze
    # Local files, per https://openlineage.io/docs/spec/naming: namespace `file`, name the path.
    NAMESPACE = 'file'.freeze

    # Sends START before the block and COMPLETE after it, or FAIL (then re-raises) if it raises,
    # describing IMPORT's source, output file(s) and lineage.
    def self.run(import)
      return yield if ENV['OPENLINEAGE_URL'].blank?

      lineage = new(import)
      lineage.emit('START')
      begin
        result = yield
      rescue StandardError => e
        lineage.emit('FAIL', e)
        raise
      end
      lineage.emit('COMPLETE')
      result
    end

    def initialize(import)
      @import = import
      @source = File.expand_path(import.source_path)
      @run_id = SecureRandom.uuid_v7
      @fields = Fields.new(import)
    end

    # A lineage backend being down mustn't fail the import itself, so this only warns.
    def emit(event_type, error = nil)
      # Resolved as the official Python client resolves them (urljoin), so the same env behaves the same:
      # a path on OPENLINEAGE_URL is kept only with a trailing slash, or set OPENLINEAGE_ENDPOINT.
      uri = URI.join(ENV.fetch('OPENLINEAGE_URL'), ENV.fetch('OPENLINEAGE_ENDPOINT', 'api/v1/lineage'))
      # Posting to OPENLINEAGE_URL is this class's whole job, so DevSkim's outbound-HTTP notice
      # (DS137038) is ignored on the two lines that make the request.
      request = Net::HTTP::Post.new(uri, 'Content-Type' => 'application/json') # DevSkim: ignore DS137038
      request['Authorization'] = "Bearer #{ENV['OPENLINEAGE_API_KEY']}" if ENV['OPENLINEAGE_API_KEY'].present?
      request.body = event(event_type, error).to_json
      options = { use_ssl: uri.scheme == 'https', open_timeout: 5, read_timeout: 10 }
      response = Net::HTTP.start(uri.host, uri.port, **options) { _1.request(request) } # DevSkim: ignore DS137038
      warn("OpenLineage: #{event_type} event rejected (HTTP #{response.code})") unless response.is_a?(Net::HTTPSuccess)
    rescue StandardError => e
      warn("OpenLineage: couldn't send #{event_type} event: #{e.message}")
    end

    def event(event_type, error = nil)
      {
        'eventType' => event_type, 'eventTime' => Time.now.utc.iso8601(3),
        'run' => { 'runId' => @run_id, 'facets' => run_facets(error) },
        'job' => { 'namespace' => ENV.fetch('OPENLINEAGE_NAMESPACE', 'belt'), 'name' => @import.job_name },
        'inputs' => [dataset(@source, schema(@fields.inputs))],
        'outputs' => outputs,
        'producer' => PRODUCER, 'schemaURL' => RUN_EVENT_SCHEMA
      }
    end

    # One output dataset per file Import writes (a mapped and a raw file per klass), each with its
    # fields' column lineage. Once the import has run, only the files it actually wrote.
    def outputs
      written = @import.files&.pluck('path')
      @fields.outputs.sort_by(&:first).filter_map do |(klass, kind), fields|
        path = @import.path_for(klass, kind)
        next if written&.exclude?(path)

        lineage = fields.transform_values do |inputs|
          { 'inputFields' => inputs.map { { 'namespace' => NAMESPACE, 'name' => @source }.merge(_1) } }
        end
        dataset(File.expand_path(path), schema(fields.keys.map { |name| { 'name' => name } }).
          merge('columnLineage' => facet(COLUMN_LINEAGE_FACET, 'fields' => lineage)))
      end
    end

    private

    def run_facets(error)
      return {} unless error

      # The class only: the message can quote source values (see import:run, which logs it in full).
      # The stack trace is code locations only, never values.
      { 'errorMessage' => facet(ERROR_FACET, 'message' => error.class.name, 'programmingLanguage' => 'Ruby',
                                             'stackTrace' => Array(error.backtrace).join("\n")) }
    end

    def dataset(name, facets)
      { 'namespace' => NAMESPACE, 'name' => name,
        'facets' => facets.merge('dataSource' => facet(DATASOURCE_FACET, 'name' => NAMESPACE, 'uri' => 'file:///')) }
    end

    def schema(fields)
      { 'schema' => facet(SCHEMA_FACET, 'fields' => fields) }
    end

    def facet(schema_url, fields)
      { '_producer' => PRODUCER, '_schemaURL' => schema_url }.merge(fields)
    end
  end
end
