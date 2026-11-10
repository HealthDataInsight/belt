require 'net/http'

# Minimal hand-written OpenLineage client, same idea as DagsterPipes: there's no Ruby client
# upstream, so import:run builds just the events it needs and POSTs them to OPENLINEAGE_URL's
# /api/v1/lineage endpoint (e.g. Marquez). The output datasets carry column-level lineage worked
# out from the mapping alone: which source column(s) feed each output field, and whether they pass
# through unchanged (IDENTITY) or are changed on the way (TRANSFORMATION).
#
# Spec: https://openlineage.io/docs/spec/object-model
class OpenLineage
  PRODUCER = 'https://github.com/HealthDataInsight/belt'.freeze
  SPEC = 'https://openlineage.io/spec'.freeze
  RUN_EVENT_SCHEMA = "#{SPEC}/2-0-2/OpenLineage.json#/$defs/RunEvent".freeze
  SCHEMA_FACET = "#{SPEC}/facets/1-1-1/SchemaDatasetFacet.json#/$defs/SchemaDatasetFacet".freeze
  COLUMN_LINEAGE_FACET = "#{SPEC}/facets/1-2-0/ColumnLineageDatasetFacet.json#/$defs/ColumnLineageDatasetFacet".freeze
  ERROR_FACET = "#{SPEC}/facets/1-0-1/ErrorMessageRunFacet.json#/$defs/ErrorMessageRunFacet".freeze
  # Field mapping options that change the value on its way from source column to output field.
  TRANSFORMING_OPTIONS = %w[clean daysafter format join map match replace split_char time].freeze
  # A non-tabular source has no columns, just text, so every field is captured from this one pseudo
  # field. That keeps the source's schema the same whichever mapping reads it.
  CONTENT = 'content'.freeze

  # Sends START before the block and COMPLETE after it, or FAIL (then re-raises) if it raises.
  # OUTPUT_PATH_FOR maps each of TABLE's klasses to the file its records are written to.
  def self.run(job_name:, table:, source_path:, output_path_for:)
    return yield if ENV['OPENLINEAGE_URL'].blank?

    lineage = new(job_name, table, source_path, output_path_for)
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

  def initialize(job_name, table, source_path, output_path_for)
    @job_name = job_name
    @table = table
    @source = File.expand_path(source_path)
    @output_path_for = output_path_for
    @run_id = SecureRandom.uuid_v7
  end

  # A lineage backend being down mustn't fail the import itself, so this only warns.
  def emit(event_type, error = nil)
    uri = URI.join(ENV.fetch('OPENLINEAGE_URL'), 'api/v1/lineage')
    request = Net::HTTP::Post.new(uri, 'Content-Type' => 'application/json')
    request['Authorization'] = "Bearer #{ENV['OPENLINEAGE_API_KEY']}" if ENV['OPENLINEAGE_API_KEY'].present?
    request.body = event(event_type, error).to_json
    response = Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == 'https',
                                                   open_timeout: 5, read_timeout: 10) { |http| http.request(request) }
    warn("OpenLineage: #{event_type} event rejected (HTTP #{response.code})") unless response.is_a?(Net::HTTPSuccess)
  rescue StandardError => e
    warn("OpenLineage: couldn't send #{event_type} event: #{e.message}")
  end

  def event(event_type, error = nil)
    {
      'eventType' => event_type, 'eventTime' => Time.now.utc.iso8601(3),
      'run' => { 'runId' => @run_id, 'facets' => run_facets(error) },
      'job' => { 'namespace' => ENV.fetch('OPENLINEAGE_NAMESPACE', 'belt'), 'name' => @job_name },
      'inputs' => [dataset(@source, schema(input_fields))],
      'outputs' => outputs,
      'producer' => PRODUCER, 'schemaURL' => RUN_EVENT_SCHEMA
    }
  end

  # One output dataset per klass, each with its fields' column lineage.
  def outputs
    output_fields.map do |klass, fields|
      lineage = fields.transform_values { |inputs| field_lineage(inputs) }
      dataset(File.expand_path(@output_path_for.call(klass)),
              schema(fields.keys.map { |name| { 'name' => name } }).
                merge('columnLineage' => facet(COLUMN_LINEAGE_FACET, 'fields' => lineage)))
    end
  end

  # {klass => {output field => [input field]}}, from ndr_import's own per-klass masking of the columns.
  # ponytail: Table#masked_mappings is private, but reusing it beats re-deriving its klass masking.
  def output_fields
    @table.send(:masked_mappings).transform_values do |columns|
      columns.reject { |column| column['do_not_capture'] }.each_with_object({}) do |column, fields|
        name = source_field(column)
        expanded = expand(column)
        Array(expanded['mappings']).each do |field_mapping|
          next unless field_mapping['field']

          (fields[field_mapping['field'].to_s] ||= []) <<
            { 'namespace' => 'file', 'name' => @source, 'field' => name,
              'transformations' => [transformation(expanded, field_mapping)] }
        end
      end
    end
  end

  private

  # The per-input `transformations` are the current spec; the field-level summary alongside them is
  # deprecated (facet 1-1-0) but still the only form Marquez reads, so both are sent.
  def field_lineage(inputs)
    transformations = inputs.flat_map { |input| input['transformations'] }
    transformed = transformations.any? { |transformation| transformation['subtype'] == 'TRANSFORMATION' }

    description = transformations.filter_map { |transformation| transformation['description'] }.uniq.join('; ')

    { 'inputFields' => inputs, 'transformationType' => transformed ? 'TRANSFORMATION' : 'IDENTITY',
      'transformationDescription' => description.presence }.compact
  end

  def run_facets(error)
    return {} unless error

    { 'errorMessage' => facet(ERROR_FACET, 'message' => error.message, 'programmingLanguage' => 'Ruby',
                                           'stackTrace' => Array(error.backtrace).join("\n")) }
  end

  # The source's fields. Only a plain tabular column is a real column in SOURCE: non-tabular
  # content, a fixed-width slice or the virtual :filename column is a pseudo field, so its
  # description says where its value really comes from.
  def input_fields
    @table.columns.reject { |column| column['do_not_capture'] }.map do |column|
      { 'name' => source_field(column), 'description' => pseudo_field_description(column) }.compact
    end.uniq
  end

  def pseudo_field_description(column)
    if column['non_tabular_cell']
      "Pseudo field: the source's text, which each field is captured from"
    elsif column['unpack_pattern']
      "Pseudo field: unpacked with #{column['unpack_pattern'].inspect}"
    elsif column['column'] == :filename
      'Pseudo field: the source file name'
    end
  end

  # Same name ndr_import itself gives a column (NdrImport::Table#column_names), or CONTENT.
  def source_field(column)
    return CONTENT if column['non_tabular_cell']

    name = column['column'] || column['standard_mapping']
    name.is_a?(Regexp) ? name.source : name.to_s
  end

  # A `standard_mapping:` column gets its field mappings from config/mappings/standard_mappings.yml,
  # merged the same way NdrImport::Mapper#standard_mapping does.
  def expand(column)
    standard = NdrImport::StandardMappings.mappings[column['standard_mapping']] if column['standard_mapping']
    return column unless standard

    standard.merge(column.except('mappings')).
      merge('mappings' => Array(standard['mappings']) + Array(column['mappings']))
  end

  # IDENTITY means the mapping doesn't change the value it reads. For non-tabular content that
  # value is what `capture` extracted, not the whole text. ponytail: that bends the spec's IDENTITY
  # a little, so the capture leads the description.
  def transformation(column, field_mapping)
    options = field_mapping.slice(*TRANSFORMING_OPTIONS)
    options['decode'] = column['decode'] if column['decode']
    steps = options.map { |option, value| "#{option}: #{value.inspect}" }
    steps.unshift(capture_description(column['non_tabular_cell'])) if column['non_tabular_cell']

    { 'type' => 'DIRECT', 'subtype' => options.empty? ? 'IDENTITY' : 'TRANSFORMATION',
      'description' => steps.join(', ').presence }.compact
  end

  def capture_description(cell)
    "capture lines #{cell['lines'].inspect} with #{cell['capture'].inspect}" +
      (cell['join'] ? " joined with #{cell['join'].inspect}" : '')
  end

  def dataset(name, facets)
    { 'namespace' => 'file', 'name' => name, 'facets' => facets }
  end

  def schema(fields)
    { 'schema' => facet(SCHEMA_FACET, 'fields' => fields) }
  end

  def facet(schema_url, fields)
    { '_producer' => PRODUCER, '_schemaURL' => schema_url }.merge(fields)
  end
end
