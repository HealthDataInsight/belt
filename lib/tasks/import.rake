# Runs a real source file through a real ndr_import mapping file and streams the result as CSV,
# JSONL or Parquet (FORMAT) into OUTPUT_DIR -- the CLI equivalent of the browser preview, for
# calling this image as an orchestration step (e.g. a Dagster shell/pipes op). See bin/import for the
# plain-CLI wrapper around this task. Named "import" rather than "transform" since a mapping can also
# just extract/reshape data, not always transform it.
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
# A klass with no records gets no files. On success a JSON manifest of the files written is printed
# to stdout -- the only thing this task prints there.
namespace :import do
  desc 'Run SOURCE through MAPPING and write FORMAT (csv/jsonl/parquet) files to OUTPUT_DIR (optional: DELIMITER)'
  task run: :environment do
    require 'csv'
    require 'json'
    require 'parquet'
    require 'ndr_import/universal_importer_helper'

    mapping_path = ENV.fetch('MAPPING') { abort('MAPPING=path/to/mapping.yml is required') }
    source_path = ENV.fetch('SOURCE') { abort('SOURCE=path/to/source_file is required') }
    output_dir = ENV.fetch('OUTPUT_DIR') { abort('OUTPUT_DIR=path/to/output_dir is required') }
    format = ENV.fetch('FORMAT') { abort('FORMAT=csv|jsonl|parquet is required') }
    unless %w[csv jsonl parquet].include?(format)
      abort("Unknown FORMAT #{format.inspect}, expected csv, jsonl or parquet")
    end

    mapping = NdrImportMapping.normalize(YAML.unsafe_load_file(mapping_path))
    table = NdrImportMapping.build_table(mapping)
    # A mapping column of `:filename` is a virtual column (never present in the source file
    # itself) -- filename_augmented_rows splices it into every row before Table#transform sees
    # it, same as the real ndr_import pipeline does via NdrImport::UniversalImporterHelper.
    filename_helper = Object.new.extend(NdrImport::UniversalImporterHelper)

    base_klass = ->(klass) { klass.split('#').first }
    source_name = File.basename(source_path, '.*')
    path_for = lambda do |klass, kind|
      File.join(output_dir, "#{source_name}.#{klass.underscore.gsub(/[^\w.-]/, '_')}.#{kind}.#{format}")
    end
    # Each record's values for each kind of file.
    kinds = { 'mapped' => ->(fields) { fields.except(:rawtext) }, 'raw' => ->(fields) { fields[:rawtext] } }
    FileUtils.mkdir_p(output_dir)

    manifest = DagsterPipes.run do |pipes|
      row_counts = Hash.new(0)
      files = []

      SourceUnpacker.each_real_path(source_path) do |real_path|
        _tablename, rows, = NdrImport::File::Registry.tables(real_path, nil,
                                                             'col_sep' => ENV['DELIMITER'].presence).first
        rows = filename_helper.filename_augmented_rows(table, rows, real_path)

        # [klass, kind] => that file's columns, in the order records first reveal them.
        columns = Hash.new { |hash, key| hash[key] = [] }
        table.transform(rows) do |instance, fields, _index|
          kinds.each { |kind, values_of| columns[[base_klass.call(instance), kind]] |= values_of.call(fields).keys }
        end

        if format == 'parquet'
          # Parquet.write_rows pulls rows from an enumerator rather than having them pushed, so each
          # file gets its own transform pass. Every column is a nullable string, same as CSV.
          # ponytail: 2 passes over SOURCE per klass; feed per-file writer threads if that's slow.
          columns.each do |(klass, kind), file_columns|
            file_rows = Enumerator.new do |yielder|
              table.transform(rows) do |instance, fields, _index|
                next unless base_klass.call(instance) == klass

                values = kinds[kind].call(fields)
                yielder << file_columns.map { |column| values[column]&.to_s }
                row_counts[klass] += 1 if kind == 'mapped'
              end
            end
            Parquet.write_rows(file_rows, schema: file_columns.map { |column| { column.to_s => 'string' } },
                                          write_to: path_for.call(klass, kind))
          end
        else
          outputs = columns.to_h do |(klass, kind), file_columns|
            path = path_for.call(klass, kind)
            out = format == 'jsonl' ? File.open(path, 'w') : CSV.open(path, 'w').tap { |csv| csv << file_columns }
            [[klass, kind], out]
          end
          begin
            table.transform(rows) do |instance, fields, _index|
              klass = base_klass.call(instance)
              kinds.each do |kind, values_of|
                values = values_of.call(fields)
                row = columns[[klass, kind]].index_with { |column| values[column] }
                outputs[[klass, kind]] << (format == 'jsonl' ? "#{row.to_json}\n" : row.values)
              end
              row_counts[klass] += 1
            end
          ensure
            outputs.each_value(&:close)
          end
        end

        files.concat(columns.map do |(klass, kind), file_columns|
          { 'path' => path_for.call(klass, kind), 'klass' => klass, 'kind' => kind,
            'total_rows' => row_counts[klass], 'columns' => file_columns.map(&:to_s) }
        end)
      end

      metadata = { 'row_count' => row_counts.values.sum, 'files' => files }
      row_counts.each { |klass, count| metadata["row_count.#{klass}"] = count }
      pipes&.report_asset_materialization(metadata)

      { 'source' => source_path, 'mapping' => mapping_path, 'format' => format, 'files' => files,
        'row_count' => row_counts.values.sum,
        'versions' => { 'ndr_import' => NdrImport::VERSION, 'ruby' => RUBY_VERSION } }
    end
    puts JSON.pretty_generate(manifest)
  rescue StandardError => e
    abort(DagsterPipes.redacted_message(e))
  end
end
