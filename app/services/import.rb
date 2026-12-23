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
  FORMATS = Writer::FORMATS.keys.freeze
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
      mapping = { 'delimiter' => delimiter }.compact.merge(mapping) if NdrImportMapping.delimited?(mapping)
      NdrImportMapping.build_table(mapping, mapping)
    end
    @format = format
    @schema = build_schema
    @job_name = mappings.first['canonical_name'].presence || File.basename(mapping_path, '.*')
    @mapping_path = mapping_path
    @source_path = source_path
    @output_dir = output_dir
    # From the mapping alone, before reading rewrites a regexp column with the cell it matched.
    @lineage = Lineage::Sqlglot.queries(self)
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

  # Writes OUTPUT_DIR/<source>.lineage.json: each mapped file written, as its Lineage::Sqlglot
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
  # regexp column with the name it matched. @lists holds, per klass and kind, the columns whose values
  # are lists -- array fields, and their columns' raw values (config/initializers/ndr_import_xml_arrays.rb)
  # -- each with its parts: none for a list of strings, or the fields of each record in a list of records.
  def build_schema
    @lists = Hash.new { |hash, klass| hash[klass] = { 'mapped' => {}, 'raw' => {} } }
    Hash.new { |hash, klass| hash[klass] = { 'mapped' => [], 'raw' => [] } }.tap do |schema|
      tables.each do |table|
        NdrImportMapping.klass_columns(table).each do |instance, columns|
          klass = self.class.base_klass(instance)
          add_to_schema(schema[klass], @lists[klass], table, columns)
        end
      end
      # A raw value is records only where columns with different parts share it.
      @lists.each_value { |lists| lists['raw'].transform_values! { _1.one? ? [] : _1 } }
    end
  end

  def add_to_schema(klass_schema, klass_lists, table, columns)
    columns.each do |column|
      next if column['do_not_capture']

      column = table.send(:standard_mapping, column['standard_mapping'], column) if column['standard_mapping']
      raw, mapped = column_fields(column)
      klass_schema['raw'] |= raw
      klass_schema['mapped'] |= mapped
      add_lists(klass_lists, column)
    end
    klass_schema['mapped'] |= ['row_identifier'] if table.row_identifier
  end

  # A column with array fields: those fields are lists, and so is its raw value.
  def add_lists(klass_lists, column)
    arrays = Array(column['mappings']).select { _1['array'] }
    return if arrays.empty?
    # A CSV cell can't hold a list, so CSV refuses a field that lands repeats as an array.
    raise ArgumentError, 'FORMAT=csv cannot write array fields, use FORMAT=jsonl or parquet' if @format == 'csv'

    arrays.each { add_list(klass_lists['mapped'], _1['field'].to_s, _1['array']) }
    add_list(klass_lists['raw'], (column['rawtext_name'] || column['column']).to_s.downcase, arrays.first['array'])
  end

  # array: { part: <name> } adds a part to the list's records; array: true leaves a list of strings.
  def add_list(lists, name, array)
    lists[name] = lists.fetch(name, []) | Array(array.is_a?(Hash) ? array['part'].to_s : nil)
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
    @writers.each_value(&:close)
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

      writer(klass, kind).push(columns.map { |column| values[column] })
    end
    @row_counts[klass] += 1
  end

  # Each klass's file of each kind, opened at its first record.
  def writer(klass, kind)
    @writers[[klass, kind]] ||=
      Writer::FORMATS.fetch(@format).new(path_for(klass, kind), schema[klass][kind], @lists[klass][kind])
  end
end
