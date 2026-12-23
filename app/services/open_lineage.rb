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
  SCHEMA_FACET = "#{SPEC}/facets/1-2-0/SchemaDatasetFacet.json#/$defs/SchemaDatasetFacet".freeze
  COLUMN_LINEAGE_FACET = "#{SPEC}/facets/1-2-0/ColumnLineageDatasetFacet.json#/$defs/ColumnLineageDatasetFacet".freeze
  DATASOURCE_FACET = "#{SPEC}/facets/1-0-1/DatasourceDatasetFacet.json#/$defs/DatasourceDatasetFacet".freeze
  ERROR_FACET = "#{SPEC}/facets/1-0-1/ErrorMessageRunFacet.json#/$defs/ErrorMessageRunFacet".freeze
  # Local files, per https://openlineage.io/docs/spec/naming: namespace `file`, name the path.
  NAMESPACE = 'file'.freeze
  # Field mapping options that change the value on its way from source column to output field.
  TRANSFORMING_OPTIONS = %w[clean daysafter format join map match replace split_char time].freeze
  # A non-tabular source has no columns, just text, so every field is captured from this one pseudo
  # field. That keeps the source's schema the same whichever mapping reads it.
  CONTENT = 'content'.freeze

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
    @tables = import.tables
    @source = File.expand_path(import.source_path)
    @run_id = SecureRandom.uuid_v7
    # Worked out now, from the mapping alone: reading the source rewrites a regexp column as the cell
    # it matched (a header, or a record's value if header_lines is wrong), which no event may carry.
    @input_fields = input_fields
    @output_fields = output_fields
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
      'inputs' => [dataset(@source, schema(@input_fields))],
      'outputs' => outputs,
      'producer' => PRODUCER, 'schemaURL' => RUN_EVENT_SCHEMA
    }
  end

  # One output dataset per file Import writes (a mapped and a raw file per klass), each with its
  # fields' column lineage. Once the import has run, only the files it actually wrote.
  def outputs
    written = @import.files&.pluck('path')
    @output_fields.sort_by(&:first).filter_map do |(klass, kind), fields|
      path = @import.path_for(klass, kind)
      next if written&.exclude?(path)

      lineage = fields.transform_values { |inputs| { 'inputFields' => inputs } }
      dataset(File.expand_path(path), schema(fields.keys.map { |name| { 'name' => name } }).
        merge('columnLineage' => facet(COLUMN_LINEAGE_FACET, 'fields' => lineage)))
    end
  end

  # {[klass, kind] => {output field => [input field]}}, from ndr_import's own per-klass masking of
  # every table's columns. Every "#n" instance of a klass, from every table, shares its klass's
  # files, as Import writes them.
  # ponytail: Table#masked_mappings is private, but reusing it beats re-deriving its klass masking.
  def output_fields
    @tables.flat_map { _1.send(:masked_mappings).to_a }.each_with_object({}) do |(instance, columns), outputs|
      klass = Import.base_klass(instance)
      columns.reject { |column| column['do_not_capture'] }.each do |column|
        input = { 'namespace' => NAMESPACE, 'name' => @source, 'field' => source_field(column) }
        each_output_field(expand(column)) do |kind, field, transformation|
          inputs = ((outputs[[klass, kind]] ||= {})[field] ||= [])
          entry = input.merge('transformations' => [transformation])
          inputs << entry unless inputs.include?(entry)
        end
      end
    end
  end

  private

  # Yields each [kind, output field, transformation] that COLUMN (expanded) feeds: its raw value,
  # named as NdrImport::Mapper#mapped_line names the rawtext key, and each of its mapped fields.
  def each_output_field(column, &)
    yield 'raw', (column['rawtext_name'] || column['column']).to_s.downcase, transformation(column, {})
    each_column_name_field(column, &)
    Array(column['mappings']).each do |field_mapping|
      yield 'mapped', field_mapping['field'].to_s, transformation(column, field_mapping) if field_mapping['field']
    end
  end

  # map_columname_to writes the mapping's name for the column, not any value from it, into a field
  # in both files. The column decides that value without its values being copied in: INDIRECT.
  def each_column_name_field(column)
    field = column['map_columname_to'].presence or return

    transformation = { 'type' => 'INDIRECT', 'description' => "map_columname_to: the column's name, not its value" }
    %w[raw mapped].each { |kind| yield kind, field.to_s, transformation }
  end

  def run_facets(error)
    return {} unless error

    # The class only: the message can quote source values (see import:run, which logs it in full).
    # The stack trace is code locations only, never values.
    { 'errorMessage' => facet(ERROR_FACET, 'message' => error.class.name, 'programmingLanguage' => 'Ruby',
                                           'stackTrace' => Array(error.backtrace).join("\n")) }
  end

  # The source's fields, from every table. Only a plain tabular column is a real column in SOURCE: non-tabular
  # content, a fixed-width slice or the virtual :filename column is a pseudo field, so its
  # description says where its value really comes from.
  def input_fields
    @tables.flat_map(&:columns).reject { |column| column['do_not_capture'] }.map do |column|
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

  # The name ndr_import itself gives a column (NdrImport::Table#column_names), or CONTENT, or :filename.
  def source_field(column)
    return CONTENT if column['non_tabular_cell']

    name = column['column'] || column['standard_mapping']
    case name
    when Regexp then name.source
    # :filename is virtual, not a source column: kept as the mapping writes it, so it can't be
    # mistaken for a real column called filename.
    when Symbol then name.inspect
    else name.to_s
    end
  end

  # A `standard_mapping:` column, unpacked with the column's own options merged over it by
  # NdrImport::Mapper#standard_mapping itself, exactly as the importer does, so no option it sets
  # (map_columname_to, rawtext_name, ...) is hidden.
  # ponytail: #standard_mapping is private, like #masked_mappings; CI breaks first if it changes.
  def expand(column)
    return column unless column['standard_mapping']

    @mapper ||= Object.new.extend(NdrImport::Mapper)
    @mapper.send(:standard_mapping, column['standard_mapping'], column) || column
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
    range = cell['lines']
    # A RegexpRange's #inspect includes its object id, different every run, so it's written like a Range.
    lines = if range.is_a?(RegexpRange)
              "#{range.begin.inspect}#{range.excl ? '...' : '..'}#{range.end.inspect}"
            else
              range.inspect
            end
    "capture lines #{lines} with #{cell['capture'].inspect}" +
      (cell['join'] ? " joined with #{cell['join'].inspect}" : '')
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
