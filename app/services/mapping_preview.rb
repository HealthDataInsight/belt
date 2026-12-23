# Runs pasted source data through an already-built ndr_import mapping (the real gem shape --
# see NdrImportMapping and MappingsController#preview, which build it before calling here).
# Supports four of ndr_import's table types: tabular (delimited source data, NdrImport::Table),
# fixed-width (raw lines unpacked by column width, NdrImport::FixedWidth::Table), non-tabular
# (free-text records delimited by a start/end line pattern, NdrImport::NonTabular::Table) and XML
# (one record per xml_record_xpath element, NdrImport::Xml::Table) -- told apart by whether
# "start_line_pattern" or "xml_record_xpath" is present or any column carries an "unpack_pattern".
class MappingPreview
  Row = Struct.new(:index, :klass, :fields, keyword_init: true)
  Result = Struct.new(:columns, :rows, :error, :highlights, :record_line_numbers, keyword_init: true) do
    # A mapping with column-level klasses yields one row per klass (instance, e.g. "Test#1") per
    # source row, each with its own fields -- so the output shows one table per klass, in the
    # order the gem first yields them, rather than one table with the union of every klass's columns.
    # Every "#n" instance shares its klass's table, as it shares its klass's files in bin/import.
    def tables
      rows.group_by { |row| row.klass && Import.base_klass(row.klass) }.transform_values do |klass_rows|
        { columns: klass_rows.flat_map { |row| row.fields.keys }.uniq, rows: klass_rows }
      end
    end
  end
  # A single character range within one source line that a non-tabular column's pattern
  # captured -- see config/initializers/ndr_import_capture_tracking.rb for how this is
  # recovered from the real ndr_import transformation, rather than reimplemented. `klasses` is
  # the capturing column's own column-level klass(es), nil when it belongs to every row.
  Highlight = Struct.new(:row_index, :column, :klasses, :line_number, :start, :finish, keyword_init: true)

  # The preview runs on every debounced keystroke, with user-written regexes, so it's bounded:
  # a source over a dropped file's sample size is refused, and one run gets TIMEOUT seconds
  # (Regexp.timeout, in config/initializers/regexp_timeout.rb, returns control from a single
  # runaway match so this deadline can fire).
  MAX_SOURCE_BYTES = SourceSampler::MAX_BYTES
  TIMEOUT = 5

  def self.call(...) = new(...).call

  def initialize(source:, mapping:, delimiter: ',')
    @source = source.to_s
    @mapping = mapping || {}
    @delimiter = delimiter.presence || ','
  end

  def call
    rows = Timeout.timeout(TIMEOUT, nil, "Preview took over #{TIMEOUT} seconds: try simpler patterns") do
      build_rows
    end
    columns = rows.flat_map { |row| row.fields.keys }.uniq
    Result.new(columns: columns, rows: rows, error: nil, highlights: @highlights || [],
               record_line_numbers: @record_line_numbers || [])
  rescue StandardError => e
    Result.new(columns: [], rows: [], error: error_message(e), highlights: [], record_line_numbers: [])
  end

  private

  def build_rows
    if @source.bytesize > MAX_SOURCE_BYTES
      raise "Source is over #{ActiveSupport::NumberHelper.number_to_human_size(MAX_SOURCE_BYTES)}: " \
            'preview a smaller sample'
    end

    table = build_table
    lines = if NdrImportMapping.xml?(@mapping) then xml_records
            elsif non_tabular? || fixed_width? then @source.split("\n")
            else CSV.parse(@source, col_sep: @delimiter)
            end

    return build_non_tabular_rows(table, lines) if non_tabular?
    return build_xml_rows(table, lines) if NdrImportMapping.xml?(@mapping)

    transform(table, lines)
  end

  def transform(table, lines)
    table.transform(lines).map do |klass, fields, index|
      Row.new(index: index, klass: klass, fields: fields.except(:rawtext))
    end
  end

  # The element or attribute each column read, per record, as ndr_import itself recorded it
  # (config/initializers/ndr_import_capture_tracking.rb), placed in the source by XmlHighlights.
  def build_xml_rows(table, records)
    Thread.current[:ndr_import_xml_nodes] = []
    table.metadata_from(@xml_root) if table.metadata_klass
    table.xmlns = @xml_root.namespace&.href
    rows = transform(table, records)
    @highlights = XmlHighlights.call(@source, Thread.current[:ndr_import_xml_nodes], table)
    rows
  ensure
    Thread.current[:ndr_import_xml_nodes] = nil
  end

  # The record elements, picked out of the source as NdrImport::File::Xml#record_elements picks them
  # for import:run. Nokogiri's default parse options recover from bad markup but never load DTDs,
  # external entities or anything off the network.
  def xml_records
    xpath = @mapping['xml_record_xpath'].presence || raise('Say which element is a record (xml_record_xpath)')
    root = @xml_root = Nokogiri::XML(@source).root || raise('Source is not XML')
    return root.xpath(xpath) unless @mapping['pattern_match_record_xpath']

    root.element_children.select { |element| element.name.match?(Regexp.new(xpath)) }
  end

  # Reads back the NdrImport::NonTabular::Record (and its Lines) that produced each row --
  # stashed via config/initializers/ndr_import_capture_tracking.rb, since Table#transform
  # normally discards them once it's extracted their plain cell values -- to build highlight
  # ranges alongside the rows.
  def build_non_tabular_rows(table, lines)
    Thread.current[:ndr_import_capture_records] = []
    rows = transform(table, lines)
    @highlights = build_highlights(Thread.current[:ndr_import_capture_records], rows)
    # Per source line, the line's position within its own record (nil outside any record) --
    # what `non_tabular_cell.lines` in the mapping YAML actually indexes against, rather than
    # the line's absolute position in the whole source (used for highlight placement).
    @record_line_numbers = table.non_tabular_lines.map(&:record_line_number)
    rows
  ensure
    Thread.current[:ndr_import_capture_records] = nil
  end

  # `records` are in source order, and a non-tabular table has no header lines, so record N is
  # what produced every row whose `index` is N -- one row per klass for a multi-klass mapping.
  # Each highlight is tagged with that index (what the output pane's cells carry as their row),
  # plus its column's klass(es), so a click in one klass's tab only lights up what it captured.
  def build_highlights(records, _rows)
    return [] unless records

    records.each_with_index.flat_map do |record, row_index|
      record.lines.flat_map do |line|
        line.capture_ranges.map do |range|
          Highlight.new(row_index: row_index, column: range[:column], klasses: column_klasses[range[:column]],
                        line_number: line.absolute_line_number,
                        start: range[:start], finish: range[:finish])
        end
      end
    end
  end

  # Keyed by the same name NdrImport::NonTabular::ColumnMapping#name (the highlight's column) uses.
  def column_klasses
    @column_klasses ||= Array(@mapping['columns']).to_h do |column|
      name = column['rawtext_name'] || column['column'] || column['standard_mapping']
      [name, column['klass'] && Array(column['klass']).flatten]
    end
  end

  # The form has a mapping-wide "Record type" as well as each column's own, so point at both.
  def error_message(error)
    return error.message unless error.message.start_with?('Missing klass')

    "#{error.message}. Give every column a record type, or set one record type for the whole mapping."
  end

  def build_table
    NdrImportMapping.build_table(@mapping)
  end

  def non_tabular?
    NdrImportMapping.non_tabular?(@mapping)
  end

  def fixed_width?
    NdrImportMapping.fixed_width?(@mapping)
  end
end
