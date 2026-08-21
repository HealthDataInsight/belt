# Runs pasted source data through an already-built ndr_import mapping (the real gem shape --
# see NdrImportMapping and MappingsController#preview, which build it before calling here).
# Supports three of ndr_import's table types: tabular (delimited source data, NdrImport::Table),
# fixed-width (raw lines unpacked by column width, NdrImport::FixedWidth::Table), and non-tabular
# (free-text records delimited by a start/end line pattern, NdrImport::NonTabular::Table) --
# told apart by whether "start_line_pattern" is present (the one field the gem itself requires
# for non-tabular mappings) or any column carries an "unpack_pattern".
class MappingPreview
  Row = Struct.new(:index, :klass, :fields, keyword_init: true)
  Result = Struct.new(:columns, :rows, :error, keyword_init: true)

  DEFAULT_KLASS = "Record"
  DEFAULT_HEADER_LINES = 1

  def self.call(...) = new(...).call

  def initialize(source:, mapping:, delimiter: ",")
    @source = source.to_s
    @mapping = mapping || {}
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
    lines = non_tabular? || fixed_width? ? @source.split("\n") : CSV.parse(@source, col_sep: @delimiter)

    table.transform(lines).map do |klass, fields, index|
      Row.new(index: index, klass: klass, fields: fields.except(:rawtext))
    end
  end

  def build_table
    raise "Add at least one column with a field to map it to" if Array(@mapping["columns"]).blank?

    if non_tabular?
      NdrImport::NonTabular::Table.new(
        "klass" => @mapping["klass"] || DEFAULT_KLASS,
        "start_line_pattern" => @mapping["start_line_pattern"],
        "end_line_pattern" => @mapping["end_line_pattern"],
        "start_in_a_record" => @mapping["start_in_a_record"],
        "end_in_a_record" => @mapping["end_in_a_record"],
        "columns" => @mapping["columns"]
      )
    elsif fixed_width?
      # No header_lines: consume_header_line assumes a pre-split column array, which a raw
      # fixed-width line isn't -- every real fixed-width mapping in the wild uses header_lines: 0.
      NdrImport::FixedWidth::Table.new(
        "klass" => @mapping["klass"] || DEFAULT_KLASS,
        "header_lines" => 0,
        "footer_lines" => @mapping["footer_lines"] || 0,
        "columns" => @mapping["columns"]
      )
    else
      NdrImport::Table.new(
        "klass" => @mapping["klass"] || DEFAULT_KLASS,
        "header_lines" => @mapping["header_lines"] || DEFAULT_HEADER_LINES,
        "footer_lines" => @mapping["footer_lines"] || 0,
        "columns" => @mapping["columns"]
      )
    end
  end

  def non_tabular?
    @mapping.key?("start_line_pattern")
  end

  def fixed_width?
    NdrImportMapping.fixed_width?(@mapping)
  end
end
