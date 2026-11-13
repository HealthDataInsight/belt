# Runs a real source file through a real ndr_import mapping file and streams the result as CSV,
# JSONL or Parquet (based on OUTPUT's extension) -- the CLI equivalent of the browser preview, for
# calling this image as an orchestration step (e.g. a Dagster shell/pipes op). See bin/import for the
# plain-CLI wrapper around this task. Named "import" rather than "transform" since a mapping can also
# just extract/reshape data, not always transform it.
#
# Unlike the browser preview (MappingPreview, which slurps the whole source into a String for a
# textarea), this reads SOURCE via NdrImport::File::Registry -- the same Zip/SevenZip/Excel/Word/
# PDF/etc handlers the real ndr_import pipeline uses, auto-picked by file extension -- which hands
# back a lazy row enumerator instead of an in-memory array. Table#transform is run over it twice
# (once to collect the full column set, once to write rows), so at most one row is ever in memory
# at a time, however large SOURCE is.
namespace :import do
  desc 'Run SOURCE through MAPPING and write CSV/JSONL/Parquet to OUTPUT (optional: DELIMITER)'
  task run: :environment do
    require 'csv'
    require 'json'
    require 'parquet'
    require 'ndr_import/universal_importer_helper'

    mapping_path = ENV.fetch('MAPPING') { abort('MAPPING=path/to/mapping.yml is required') }
    source_path = ENV.fetch('SOURCE') { abort('SOURCE=path/to/source_file is required') }
    output_path = ENV.fetch('OUTPUT') { abort('OUTPUT=path/to/output.csv is required') }

    mapping = NdrImportMapping.normalize(YAML.unsafe_load_file(mapping_path))
    table = NdrImportMapping.build_table(mapping)
    # A mapping column of `:filename` is a virtual column (never present in the source file
    # itself) -- filename_augmented_rows splices it into every row before Table#transform sees
    # it, same as the real ndr_import pipeline does via NdrImport::UniversalImporterHelper.
    filename_helper = Object.new.extend(NdrImport::UniversalImporterHelper)

    ext = File.extname(output_path).downcase
    jsonl = ext == '.jsonl'
    parquet = ext == '.parquet'
    warn('Unrecognised OUTPUT extension, defaulting to CSV') unless jsonl || parquet || ext == '.csv'
    # A multi-klass mapping (more than one distinct klass across its columns) yields one record per
    # klass instance per source row, each with its own fields -- so each klass gets its own file next
    # to OUTPUT, named by the snake_cased klass as ndr_parquet does, e.g. out/result.csv ->
    # out/result.pathology_test.csv for "PathologyTest". Instances of one klass ("Test#1",
    # "Test#2") are the same kind of record, so share that file, as ndr_parquet does. A mapping with
    # only one distinct klass, whether set at table or column level, still writes OUTPUT itself.
    # Same klass list ndr_import's Table#masked_mappings derives, less the "#n" instance suffixes.
    base_klass = ->(klass) { klass.split('#').first }
    klasses = (table.klass ? [table.klass] : table.columns.pluck('klass').flatten.compact).map(&base_klass).uniq
    single_klass = klasses.one?
    output_path_for = lambda do |klass|
      return output_path if single_klass

      ext = File.extname(output_path)
      name = klass.underscore.gsub(/[^\w.-]/, '_') # "Rtds::TreatmentKlass" -> "rtds_treatment_klass"
      File.join(File.dirname(output_path), "#{File.basename(output_path, ext)}.#{name}#{ext}")
    end

    DagsterPipes.run do |pipes|
      row_counts = Hash.new(0)

      SourceUnpacker.each_real_path(source_path) do |real_path|
        _tablename, rows, = NdrImport::File::Registry.tables(real_path, nil,
                                                             'col_sep' => ENV['DELIMITER'].presence).first
        rows = filename_helper.filename_augmented_rows(table, rows, real_path)

        columns = Hash.new { |hash, klass| hash[klass] = [] }
        raw_columns = Hash.new { |hash, klass| hash[klass] = [] }
        columns[klasses.first] if single_klass # a single-klass OUTPUT is written even with no rows
        table.transform(rows) do |klass, fields, _index|
          columns[base_klass.call(klass)] |= fields.except(:rawtext).keys
          raw_columns[base_klass.call(klass)] |= fields[:rawtext].keys if parquet
        end

        if parquet
          # Parquet.write_rows pulls rows from an enumerator rather than having them pushed, so each
          # file gets its own transform pass. Every column is a nullable string, same as CSV. Like
          # ndr_parquet, each klass also gets a raw file (out.raw.parquet / out.Klass.raw.parquet)
          # of the source values before mapping, keyed by rawtext_name or the downcased column name.
          # ponytail: 2 passes over SOURCE per klass; feed per-file writer threads if that's slow.
          write_parquet = lambda do |klass, file_columns, path, &values_of|
            written = 0
            file_rows = Enumerator.new do |yielder|
              table.transform(rows) do |instance, fields, _index|
                next unless base_klass.call(instance) == klass

                values = values_of.call(fields)
                yielder << file_columns.map { |column| values[column]&.to_s }
                written += 1
              end
            end
            Parquet.write_rows(file_rows, schema: file_columns.map { |column| { column.to_s => 'string' } },
                                          write_to: path)
            written
          end

          columns.each do |klass, klass_columns|
            path = output_path_for.call(klass)
            ext = File.extname(path)
            row_counts[klass] += write_parquet.call(klass, klass_columns, path) { |fields| fields }
            raw_path = "#{path.delete_suffix(ext)}.raw#{ext}"
            write_parquet.call(klass, raw_columns[klass], raw_path) { |fields| fields[:rawtext] }
          end
          next
        end

        outputs = columns.to_h do |klass, klass_columns|
          path = output_path_for.call(klass)
          out = jsonl ? File.open(path, 'w') : CSV.open(path, 'w').tap { |csv| csv << klass_columns }
          [klass, out]
        end
        begin
          table.transform(rows) do |instance, fields, _index|
            klass = base_klass.call(instance)
            values = columns[klass].index_with { |column| fields[column] }
            outputs[klass] << (jsonl ? "#{values.to_json}\n" : values.values)
            row_counts[klass] += 1
          end
        ensure
          outputs.each_value(&:close)
        end
      end

      metadata = { 'row_count' => row_counts.values.sum }
      row_counts.each { |klass, count| metadata["row_count.#{klass}"] = count } unless single_klass
      pipes&.report_asset_materialization(metadata)
    end
  rescue StandardError => e
    abort(e.message)
  end
end
