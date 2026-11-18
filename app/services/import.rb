require 'csv'
require 'json'
require 'parquet'
require 'ndr_import/universal_importer_helper'

# Runs a real source file through a real ndr_import mapping file and streams the result as CSV,
# JSONL or Parquet (FORMAT) into OUTPUT_DIR -- the CLI equivalent of the browser preview. import:run
# (and bin/import around it) is the only caller; reporters like DagsterPipes and OpenLineage wrap #run.
#
# Unlike the browser preview (MappingPreview, which slurps the whole source into a String for a
# textarea), this reads SOURCE via NdrImport::File::Registry -- the same Zip/SevenZip/Excel/Word/
# PDF/etc handlers the real ndr_import pipeline uses, auto-picked by file extension -- which hands
# back a lazy row enumerator instead of an in-memory array. Table#transform is run over it more than
# once (once to collect the full column set, then to write rows), so at most one row is ever in
# memory at a time, however large SOURCE is.
#
# Output files are named as ndr_parquet names them, whatever the FORMAT and however many klasses the
# mapping has: OUTPUT_DIR/<source>.<klass.underscore>.mapped.<format> for the mapped fields, plus a
# .raw.<format> alongside holding each record's source values before mapping (keyed by rawtext_name
# or the downcased source column name). <source> is SOURCE's basename without its extension (the
# archive's own name for a .zip/.7z). Every "#n" instance of a klass ("Test#1", "Test#2") shares its
# klass's files, and a namespaced klass is flattened ("Rtds::TreatmentKlass" -> rtds_treatment_klass).
# A klass with no records gets no files.
class Import
  FORMATS = %w[csv jsonl parquet].freeze
  # Each record's values for each kind of file.
  KINDS = { 'mapped' => ->(fields) { fields.except(:rawtext) }, 'raw' => ->(fields) { fields[:rawtext] } }.freeze

  attr_reader :table, :source_path, :job_name, :files

  def self.base_klass(klass)
    klass.split('#').first
  end

  def initialize(mapping_path, source_path, output_dir, format, delimiter = nil)
    unless FORMATS.include?(format)
      raise ArgumentError,
            "Unknown FORMAT #{format.inspect}, expected csv, jsonl or parquet"
    end

    mapping = NdrImportMapping.normalize(YAML.unsafe_load_file(mapping_path))
    @table = NdrImportMapping.build_table(mapping)
    @job_name = mapping['canonical_name'].presence || File.basename(mapping_path, '.*')
    @mapping_path = mapping_path
    @source_path = source_path
    @output_dir = output_dir
    @format = format
    @delimiter = delimiter
  end

  def path_for(klass, kind)
    File.join(@output_dir,
              "#{File.basename(source_path, '.*')}.#{klass.underscore.gsub(/[^\w.-]/, '_')}.#{kind}.#{@format}")
  end

  # Writes the output files and returns reporter metadata: row counts and the files written.
  def run
    FileUtils.mkdir_p(@output_dir)
    @row_counts = Hash.new(0)
    @files = []
    SourceUnpacker.each_real_path(source_path) { |real_path| write(real_path) }

    metadata = { 'row_count' => @row_counts.values.sum, 'files' => files }
    @row_counts.each { |klass, count| metadata["row_count.#{klass}"] = count }
    metadata
  end

  # What #run wrote, for import:run to print as JSON.
  def manifest
    { 'source' => source_path, 'mapping' => @mapping_path, 'format' => @format, 'files' => files,
      'row_count' => @row_counts.values.sum,
      'versions' => { 'ndr_import' => NdrImport::VERSION, 'ruby' => RUBY_VERSION } }
  end

  private

  def write(real_path)
    rows = rows_for(real_path)
    columns = columns_for(rows)
    @format == 'parquet' ? write_parquet(rows, columns) : write_streamed(rows, columns)

    files.concat(columns.map do |(klass, kind), file_columns|
      { 'path' => path_for(klass, kind), 'klass' => klass, 'kind' => kind,
        'total_rows' => @row_counts[klass], 'columns' => file_columns.map(&:to_s) }
    end)
  end

  # A mapping column of `:filename` is a virtual column (never present in the source file itself) --
  # filename_augmented_rows splices it into every row before Table#transform sees it, same as the
  # real ndr_import pipeline does via NdrImport::UniversalImporterHelper.
  def rows_for(real_path)
    _tablename, rows, = NdrImport::File::Registry.tables(real_path, nil, 'col_sep' => @delimiter).first
    Object.new.extend(NdrImport::UniversalImporterHelper).filename_augmented_rows(table, rows, real_path)
  end

  # [klass, kind] => that file's columns, in the order records first reveal them.
  def columns_for(rows)
    columns = Hash.new { |hash, key| hash[key] = [] }
    table.transform(rows) do |instance, fields, _index|
      KINDS.each { |kind, values_of| columns[[self.class.base_klass(instance), kind]] |= values_of.call(fields).keys }
    end
    columns
  end

  # Parquet.write_rows pulls rows from an enumerator rather than having them pushed, so each file
  # gets its own transform pass. Every column is a nullable string, same as CSV.
  # ponytail: 2 passes over SOURCE per klass; feed per-file writer threads if that's slow.
  def write_parquet(rows, columns)
    columns.each do |(klass, kind), file_columns|
      file_rows = Enumerator.new do |yielder|
        table.transform(rows) do |instance, fields, _index|
          next unless self.class.base_klass(instance) == klass

          values = KINDS[kind].call(fields)
          yielder << file_columns.map { |column| values[column]&.to_s }
          @row_counts[klass] += 1 if kind == 'mapped'
        end
      end
      Parquet.write_rows(file_rows, schema: file_columns.map { |column| { column.to_s => 'string' } },
                                    write_to: path_for(klass, kind))
    end
  end

  def write_streamed(rows, columns)
    outputs = columns.to_h { |(klass, kind), file_columns| [[klass, kind], open_output(klass, kind, file_columns)] }
    table.transform(rows) do |instance, fields, _index|
      klass = self.class.base_klass(instance)
      KINDS.each do |kind, values_of|
        values = values_of.call(fields)
        row = columns[[klass, kind]].index_with { |column| values[column] }
        outputs[[klass, kind]] << (@format == 'jsonl' ? "#{row.to_json}\n" : row.values)
      end
      @row_counts[klass] += 1
    end
  ensure
    outputs&.each_value(&:close)
  end

  def open_output(klass, kind, columns)
    path = path_for(klass, kind)
    @format == 'jsonl' ? File.open(path, 'w') : CSV.open(path, 'w').tap { |csv| csv << columns }
  end
end
