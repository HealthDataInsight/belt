require "yaml"

# Runs pasted source data through a pasted ndr_import mapping definition.
class MappingPreview
  Row = Struct.new(:index, :klass, :fields, keyword_init: true)
  Result = Struct.new(:columns, :rows, :error, keyword_init: true)

  DEFAULT_KLASS = "Record"
  DEFAULT_HEADER_LINES = 1

  # ndr_import mapping hashes are plain data (strings/symbols/dates/regexps),
  # never arbitrary Ruby objects, so safe_load is sufficient and avoids the
  # code-execution risk of YAML.load on this user-supplied text.
  PERMITTED_YAML_CLASSES = [Symbol, Date, Time, Regexp].freeze

  def self.call(...) = new(...).call

  def initialize(source:, mapping_yaml:, delimiter: ",")
    @source = source.to_s
    @mapping_yaml = mapping_yaml.to_s
    @delimiter = delimiter.presence || ","
  end

  def call
    rows = build_rows
    columns = rows.flat_map { |row| row.fields.keys }.uniq
    Result.new(columns: columns, rows: rows, error: nil)
  rescue StandardError => e
    Result.new(columns: [], rows: [], error: e.message)
  end

  private

  def build_rows
    table = build_table
    lines = CSV.parse(@source, col_sep: @delimiter)

    table.transform(lines).map do |klass, fields, index|
      Row.new(index: index, klass: klass, fields: fields.except(:rawtext))
    end
  end

  def build_table
    mapping = YAML.safe_load(@mapping_yaml, permitted_classes: PERMITTED_YAML_CLASSES)
    unless mapping.is_a?(Hash) && mapping["columns"].is_a?(Array)
      raise "Mapping must be a YAML hash with a 'columns' list, e.g. { columns: [...] }"
    end

    NdrImport::Table.new(
      "klass" => mapping["klass"] || DEFAULT_KLASS,
      "header_lines" => mapping["header_lines"] || DEFAULT_HEADER_LINES,
      "footer_lines" => mapping["footer_lines"] || 0,
      "columns" => mapping["columns"]
    )
  end
end
