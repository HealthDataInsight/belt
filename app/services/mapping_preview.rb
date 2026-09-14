# Runs pasted source data through an already-built ndr_import mapping (the real gem shape --
# see NdrImportMapping and MappingsController#preview, which build it before calling here).
# Supports three of ndr_import's table types: tabular (delimited source data, NdrImport::Table),
# fixed-width (raw lines unpacked by column width, NdrImport::FixedWidth::Table), and non-tabular
# (free-text records delimited by a start/end line pattern, NdrImport::NonTabular::Table) --
# told apart by whether "start_line_pattern" is present (the one field the gem itself requires
# for non-tabular mappings) or any column carries an "unpack_pattern".
class MappingPreview
  Row = Struct.new(:index, :klass, :fields, keyword_init: true)
  Result = Struct.new(:columns, :rows, :error, :highlights, :record_line_numbers, keyword_init: true)
  # A single character range within one source line that a non-tabular column's pattern
  # captured -- see config/initializers/ndr_import_capture_tracking.rb for how this is
  # recovered from the real ndr_import transformation, rather than reimplemented.
  Highlight = Struct.new(:row_index, :column, :line_number, :start, :finish, keyword_init: true)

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
    Result.new(columns: columns, rows: rows, error: nil, highlights: @highlights || [],
               record_line_numbers: @record_line_numbers || [])
  rescue StandardError => e
    Result.new(columns: [], rows: [], error: e.message, highlights: [], record_line_numbers: [])
  end

  private

  def build_rows
    table = build_table
    lines = non_tabular? || fixed_width? ? @source.split("\n") : CSV.parse(@source, col_sep: @delimiter)

    return build_non_tabular_rows(table, lines) if non_tabular?

    table.transform(lines).map do |klass, fields, index|
      Row.new(index: index, klass: klass, fields: fields.except(:rawtext))
    end
  end

  # Reads back the NdrImport::NonTabular::Record (and its Lines) that produced each row --
  # stashed via config/initializers/ndr_import_capture_tracking.rb, since Table#transform
  # normally discards them once it's extracted their plain cell values -- to build highlight
  # ranges alongside the rows.
  def build_non_tabular_rows(table, lines)
    Thread.current[:ndr_import_capture_records] = []
    rows = table.transform(lines).map do |klass, fields, index|
      Row.new(index: index, klass: klass, fields: fields.except(:rawtext))
    end
    @highlights = build_highlights(Thread.current[:ndr_import_capture_records], rows)
    # Per source line, the line's position within its own record (nil outside any record) --
    # what `non_tabular_cell.lines` in the mapping YAML actually indexes against, rather than
    # the line's absolute position in the whole source (used for highlight placement).
    @record_line_numbers = table.non_tabular_lines.map(&:record_line_number)
    rows
  ensure
    Thread.current[:ndr_import_capture_records] = nil
  end

  # `records` lines up 1:1 with `rows` in order (Table#transform yields rows in the same order
  # Record#tabulate is called) for the single-klass mappings this app supports. A length
  # mismatch means a multi-klass mapping yielded a different row count than there were
  # records -- out of scope, so highlighting is skipped rather than guessed at.
  def build_highlights(records, rows)
    return [] unless records && records.length == rows.length

    records.each_with_index.flat_map do |record, row_index|
      record.lines.flat_map do |line|
        line.capture_ranges.map do |range|
          Highlight.new(row_index: row_index, column: range[:column],
                        line_number: line.absolute_line_number,
                        start: range[:start], finish: range[:finish])
        end
      end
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
