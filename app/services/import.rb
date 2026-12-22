require 'csv'
require 'json'
require 'parquet'

# Runs a real source file through a real ndr_import mapping file and streams the result as CSV,
# JSONL or Parquet (FORMAT) into OUTPUT_DIR -- the CLI equivalent of the browser preview. import:run
# (and bin/import around it) is the only caller; reporters like DagsterPipes and OpenLineage wrap #run.
#
# Unlike the browser preview (MappingPreview, which slurps the whole source into a String for a
# textarea), this reads SOURCE via ndr_import's UniversalImporterHelper#extract (see SourceExtractor),
# as ndr_parquet does: every file in a .zip/.7z and every table or sheet in each file, through the
# same Zip/SevenZip/Excel/Word/PDF/etc handlers the real ndr_import pipeline uses, auto-picked by file
# extension. MAPPING is a list of tables, as ndr_import's own mapping files are (a single table is a
# list of one), and each file and table is read with the first whose filename_pattern/
# tablename_pattern matches it; one that none match is skipped and listed in the manifest. Rows are
# read lazily in one pass over SOURCE, so at most one row is in memory at a time (plus a bounded
# queue per Parquet file), however large SOURCE is.
#
# Each klass's columns come from the mapping, not the data: every field mapped to it (across its
# "#n" instances and every table), in mapping order, even one blank in every row. A record field
# that isn't in the mapping fails the import.
#
# Output files are named as ndr_parquet names them, whatever the FORMAT and however many klasses the
# mapping has: OUTPUT_DIR/<source>.<klass.underscore>.mapped.<format> for the mapped fields, plus a
# .raw.<format> alongside holding each record's source values before mapping (keyed by rawtext_name
# or the downcased source column name). <source> is SOURCE's basename without its extension (the
# archive's own name for a .zip/.7z). Every "#n" instance of a klass ("Test#1", "Test#2") shares its
# klass's files, and a namespaced klass is flattened ("Rtds::TreatmentKlass" -> rtds_treatment_klass).
# Records of the same klass from every file and table go in the same files. A klass with no records
# gets no files.
class Import
  FORMATS = %w[csv jsonl parquet].freeze
  # Each record's values for each kind of file.
  KINDS = { 'mapped' => ->(fields) { fields.except(:rawtext) }, 'raw' => ->(fields) { fields[:rawtext] } }.freeze

  attr_reader :tables, :schema, :source_path, :mapping_path, :job_name, :files

  def self.base_klass(klass)
    klass.split('#').first
  end

  def initialize(mapping_path, source_path, output_dir, format, delimiter = nil)
    unless FORMATS.include?(format)
      raise ArgumentError, "Unknown FORMAT #{format.inspect}, expected csv, jsonl or parquet"
    end

    # A mapping file is a list of tables, as ndr_import's own are; a single table is a list of one.
    # DELIMITER is the fallback for a tabular table with no delimiter of its own.
    mappings = Array.wrap(YAML.unsafe_load_file(mapping_path)).map { NdrImportMapping.normalize(_1) }
    @tables = mappings.map do |mapping|
      mapping = { 'delimiter' => delimiter }.compact.merge(mapping) unless NdrImportMapping.non_tabular?(mapping)
      NdrImportMapping.build_table(mapping, mapping)
    end
    @schema = build_schema
    @job_name = mappings.first['canonical_name'].presence || File.basename(mapping_path, '.*')
    @mapping_path = mapping_path
    @source_path = source_path
    @output_dir = output_dir
    @format = format
    # From the mapping alone, before reading rewrites a regexp column with the cell it matched.
    @lineage = SqlglotLineage.queries(self)
  end

  def path_for(klass, kind)
    File.join(@output_dir,
              "#{File.basename(source_path, '.*')}.#{klass.underscore.gsub(/[^\w.-]/, '_')}.#{kind}.#{@format}")
  end

  # Writes the files and returns the reporters' metadata: row counts and the files written.
  def run
    FileUtils.mkdir_p(@output_dir)
    @row_counts = Hash.new(0)
    @inputs = []
    @skipped = []
    write_all
    @files = @writers.keys.map do |klass, kind|
      { 'path' => path_for(klass, kind), 'klass' => klass, 'kind' => kind,
        'total_rows' => @row_counts[klass], 'columns' => schema[klass][kind] }
    end
    metadata = { 'row_count' => @row_counts.values.sum, 'files' => files }
    @row_counts.each { |klass, count| metadata["row_count.#{klass}"] = count }
    metadata
  end

  # What #run read and wrote, for import:run to print as JSON.
  def manifest
    { 'source' => source_path, 'mapping' => @mapping_path, 'format' => @format, 'inputs' => @inputs,
      'skipped' => @skipped, 'files' => files, 'lineage' => @lineage_path, 'row_count' => @row_counts.values.sum,
      'versions' => { 'ndr_import' => NdrImport::VERSION, 'ruby' => RUBY_VERSION } }
  end

  # Writes OUTPUT_DIR/<source>.lineage.json: each mapped file written, as its SqlglotLineage
  # {table name => SQL}, which is sqlglot lineage()'s `sources` as it stands. Returns its path.
  def write_lineage
    @lineage_path = File.join(@output_dir, "#{File.basename(source_path, '.*')}.lineage.json")
    File.write(@lineage_path, "#{JSON.pretty_generate(lineage)}\n")
    @lineage_path
  end

  private

  def lineage
    files.select { _1['kind'] == 'mapped' }.to_h { |file| @lineage[file['klass']] }
  end

  # Each base klass's columns, from the mapping: the union across its #n instances and every table
  # that maps to it, in mapping order. Built before any reading, as reading a header replaces a
  # regexp column with the name it matched.
  def build_schema
    Hash.new { |hash, klass| hash[klass] = { 'mapped' => [], 'raw' => [] } }.tap do |schema|
      tables.each do |table|
        table.send(:masked_mappings).each do |instance, columns|
          add_to_schema(schema[self.class.base_klass(instance)], table, columns)
        end
      end
    end
  end

  def add_to_schema(klass_schema, table, columns)
    columns.each do |column|
      next if column['do_not_capture']

      column = table.send(:standard_mapping, column['standard_mapping'], column) if column['standard_mapping']
      raw, mapped = column_fields(column)
      klass_schema['raw'] |= raw
      klass_schema['mapped'] |= mapped
    end
    klass_schema['mapped'] |= ['row_identifier'] if table.row_identifier
  end

  # A column's [raw fields, mapped fields]. map_columname_to writes a field in both.
  def column_fields(column)
    # A regexp column's name is only known from the source's header, so it needs a rawtext_name.
    raw_name = column['rawtext_name'] || column['column']
    raw = raw_name.is_a?(Regexp) ? [] : [raw_name.to_s.downcase]
    mapped = Array(column['mappings']).map { |field_mapping| field_mapping['field'].to_s }
    named = Array(column['map_columname_to'].presence&.to_s)
    [raw + named, mapped + named]
  end

  # One pass over every file and table in SOURCE, each record going to its klass's files.
  def write_all
    @writers = {}
    SourceUnpacker.with_scratch_copy(source_path) do |input_path, dir|
      extractor = SourceExtractor.new(tables, dir.join('unzipped'))
      extractor.extract(input_path) { |table, rows| write_table(table, rows, extractor.current_input) }
      @skipped = extractor.skipped
    end
    @skipped.each { |input| warn "Skipped #{input.compact.values.join(', ')}: no mapping matches it" }
  ensure
    @writers.each_value { |_push, close| close.call }
  end

  def write_table(table, rows, input)
    input = input.merge('row_count' => 0)
    @inputs << input
    table.transform(rows) do |instance, fields, _index|
      write_record(self.class.base_klass(instance), fields)
      input['row_count'] += 1
    end
  end

  def write_record(klass, fields)
    KINDS.each do |kind, values_of|
      columns = schema[klass][kind]
      values = values_of.call(fields).transform_keys(&:to_s)
      unknown = values.keys - columns
      raise "#{klass} #{kind} field(s) #{unknown.join(', ')} not in the mapping" if unknown.any?

      @writers[[klass, kind]] ||= open_writer(path_for(klass, kind), columns)
      @writers[[klass, kind]].first.call(columns.map { |column| values[column] })
    end
    @row_counts[klass] += 1
  end

  # A writer is [push(row), close], row being the file's columns' values.
  def open_writer(path, columns)
    case @format
    when 'csv'
      csv = CSV.open(path, 'w').tap { |file| file << columns }
      [->(row) { csv << row }, -> { csv.close }]
    when 'jsonl'
      file = File.new(path, 'w') # closed with the other writers
      [->(row) { file << "#{columns.zip(row).to_h.to_json}\n" }, -> { file.close }]
    else
      parquet_writer(path, columns)
    end
  end

  # Parquet.write_rows pulls its rows, so it runs in a thread of its own, fed from the one pass over
  # the source through a bounded queue. Every column is a nullable string, same as CSV.
  def parquet_writer(path, columns)
    queue = SizedQueue.new(1000)
    thread = Thread.new do
      rows = Enumerator.new { |yielder| while (row = queue.pop) do yielder << row end }
      Parquet.write_rows(rows, schema: columns.map { |column| { column => 'string' } }, write_to: path)
    ensure
      queue.close # so a failed writer stops the pass instead of blocking it
    end
    thread.report_on_exception = false
    close = lambda do
      queue.close
      thread.value
    end
    [->(row) { queue << row.map { |value| value&.to_s } }, close]
  end
end
