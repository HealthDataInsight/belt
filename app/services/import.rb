require 'csv'
require 'json'
require 'ndr_import/universal_importer_helper'

# Runs a real source file through a real ndr_import mapping file and streams the result as CSV or
# JSONL (based on OUTPUT's extension) -- the CLI equivalent of the browser preview. import:run (and
# bin/import around it) is the only caller; reporters like DagsterPipes and OpenLineage wrap #run.
#
# Unlike the browser preview (MappingPreview, which slurps the whole source into a String for a
# textarea), this reads SOURCE via NdrImport::File::Registry -- the same Zip/SevenZip/Excel/Word/
# PDF/etc handlers the real ndr_import pipeline uses, auto-picked by file extension -- which hands
# back a lazy row enumerator instead of an in-memory array. Table#transform is run over it twice
# (once to collect the full column set, once to write rows), so at most one row is ever in memory
# at a time, however large SOURCE is.
class Import
  attr_reader :table, :source_path, :job_name

  def initialize(mapping_path, source_path, output_path, delimiter = nil)
    mapping = NdrImportMapping.normalize(YAML.unsafe_load_file(mapping_path))
    @table = NdrImportMapping.build_table(mapping)
    @job_name = mapping['canonical_name'].presence || File.basename(mapping_path, '.*')
    @source_path = source_path
    @output_path = output_path
    @delimiter = delimiter
    @jsonl = File.extname(output_path).downcase == '.jsonl'
    # Same klass list ndr_import's Table#masked_mappings derives.
    @klasses = table.klass ? [table.klass] : table.columns.pluck('klass').flatten.compact.uniq
  end

  # A multi-klass mapping (more than one distinct klass across its columns) yields one record per
  # klass instance per source row, each with its own fields -- so each gets its own file next to
  # OUTPUT, e.g. out/result.csv -> out/result.Test_1.csv for "Test#1". A mapping with only one
  # distinct klass, whether set at table or column level, still writes OUTPUT itself.
  def output_path_for(klass)
    return @output_path if @klasses.one?

    ext = File.extname(@output_path)
    File.join(File.dirname(@output_path), "#{File.basename(@output_path, ext)}.#{klass.gsub(/[^\w.-]/, '_')}#{ext}")
  end

  # Writes the output file(s) and returns their row counts, as reporter metadata.
  def run
    warn('Unrecognised OUTPUT extension, defaulting to CSV') unless @jsonl || @output_path.end_with?('.csv')

    row_counts = Hash.new(0)
    SourceUnpacker.each_real_path(source_path) { |real_path| write(real_path, row_counts) }

    metadata = { 'row_count' => row_counts.values.sum }
    row_counts.each { |klass, count| metadata["row_count.#{klass}"] = count } unless @klasses.one?
    metadata
  end

  private

  def write(real_path, row_counts)
    rows = rows_for(real_path)
    columns = columns_for(rows)
    outputs = columns.to_h { |klass, klass_columns| [klass, open_output(klass, klass_columns)] }
    begin
      table.transform(rows) do |klass, fields, _index|
        values = columns[klass].index_with { |column| fields[column] }
        outputs[klass] << (@jsonl ? "#{values.to_json}\n" : values.values)
        row_counts[klass] += 1
      end
    ensure
      outputs.each_value(&:close)
    end
  end

  # {klass => its output columns}, from a first pass over ROWS.
  def columns_for(rows)
    columns = Hash.new { |hash, klass| hash[klass] = [] }
    columns[@klasses.first] if @klasses.one? # a single-klass OUTPUT is written even with no rows
    table.transform(rows) { |klass, fields, _index| columns[klass] |= fields.except(:rawtext).keys }
    columns
  end

  # A mapping column of `:filename` is a virtual column (never present in the source file itself) --
  # filename_augmented_rows splices it into every row before Table#transform sees it, same as the
  # real ndr_import pipeline does via NdrImport::UniversalImporterHelper.
  def rows_for(real_path)
    _tablename, rows, = NdrImport::File::Registry.tables(real_path, nil, 'col_sep' => @delimiter).first
    Object.new.extend(NdrImport::UniversalImporterHelper).filename_augmented_rows(table, rows, real_path)
  end

  def open_output(klass, columns)
    path = output_path_for(klass)
    @jsonl ? File.open(path, 'w') : CSV.open(path, 'w').tap { |csv| csv << columns }
  end
end
