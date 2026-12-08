# Runs a real source file through a real ndr_import mapping file and streams the result as CSV,
# JSONL or Parquet (FORMAT) into OUTPUT_DIR -- the CLI equivalent of the browser preview, for
# calling this image as an orchestration step (e.g. a Dagster shell/pipes op). See bin/import for the
# plain-CLI wrapper around this task. Named "import" rather than "transform" since a mapping can also
# just extract/reshape data, not always transform it.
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
# gets no files. On success a JSON manifest of the inputs read and files written is printed to
# stdout -- the only thing this task prints there.
namespace :import do
  desc 'Run SOURCE through MAPPING and write FORMAT (csv/jsonl/parquet) files to OUTPUT_DIR (optional: DELIMITER, for tables with no delimiter)'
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

    # A mapping file is a list of tables, as ndr_import's own are; a single table is a list of one.
    # DELIMITER is the fallback for a tabular table with no delimiter of its own.
    loaded = YAML.unsafe_load_file(mapping_path)
    tables = (loaded.is_a?(Array) ? loaded : [loaded]).map do |entry|
      mapping = NdrImportMapping.normalize(entry)
      unless NdrImportMapping.non_tabular?(mapping)
        mapping = { 'delimiter' => ENV['DELIMITER'].presence }.compact.merge(mapping)
      end
      NdrImportMapping.build_table(mapping, mapping)
    end

    base_klass = ->(klass) { klass.split('#').first }

    # Each base klass's columns, from the mapping: the union across its #n instances and every table
    # that maps to it, in mapping order. A record field that isn't here fails the import.
    schema = Hash.new { |hash, klass| hash[klass] = { 'mapped' => [], 'raw' => [] } }
    tables.each do |table|
      table.send(:masked_mappings).each do |instance, columns|
        klass_schema = schema[base_klass.call(instance)]
        columns.each do |column|
          next if column['do_not_capture']

          column = table.send(:standard_mapping, column['standard_mapping'], column) if column['standard_mapping']
          # A regexp column's name is only known from the source's header, so it needs a rawtext_name.
          raw_name = column['rawtext_name'] || column['column']
          klass_schema['raw'] |= [raw_name.to_s.downcase] unless raw_name.is_a?(Regexp)
          klass_schema['mapped'] |= Array(column['mappings']).map { |field_mapping| field_mapping['field'].to_s }
          next if column['map_columname_to'].blank?

          klass_schema['mapped'] |= [column['map_columname_to'].to_s]
          klass_schema['raw'] |= [column['map_columname_to'].to_s]
        end
        klass_schema['mapped'] |= ['row_identifier'] if table.row_identifier
      end
    end

    source_name = File.basename(source_path, '.*')
    path_for = lambda do |klass, kind|
      File.join(output_dir, "#{source_name}.#{klass.underscore.gsub(/[^\w.-]/, '_')}.#{kind}.#{format}")
    end
    # Each record's values for each kind of file.
    kinds = { 'mapped' => ->(fields) { fields.except(:rawtext) }, 'raw' => ->(fields) { fields[:rawtext] } }
    # A writer is [push(row), close], row being the file's columns' values.
    open_writer = lambda do |path, columns|
      case format
      when 'csv'
        csv = CSV.open(path, 'w').tap { |file| file << columns }
        [->(row) { csv << row }, -> { csv.close }]
      when 'jsonl'
        file = File.new(path, 'w') # closed with the other writers
        [->(row) { file << "#{columns.zip(row).to_h.to_json}\n" }, -> { file.close }]
      else
        # Parquet.write_rows pulls its rows, so it runs in a thread of its own, fed from this one pass
        # over the source through a bounded queue. Every column is a nullable string, same as CSV.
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
    FileUtils.mkdir_p(output_dir)

    manifest = DagsterPipes.run do |pipes|
      row_counts = Hash.new(0)
      writers = {}
      inputs = []
      skipped = []

      begin
        SourceUnpacker.with_scratch_copy(source_path) do |input_path, dir|
          extractor = SourceExtractor.new(tables, dir.join('unzipped'))
          extractor.extract(input_path) do |table, rows|
            input = extractor.current_input.merge('row_count' => 0)
            inputs << input
            table.transform(rows) do |instance, fields, _index|
              klass = base_klass.call(instance)
              kinds.each do |kind, values_of|
                columns = schema[klass][kind]
                values = values_of.call(fields).transform_keys(&:to_s)
                unknown = values.keys - columns
                raise "#{klass} #{kind} field(s) #{unknown.join(', ')} not in the mapping" if unknown.any?

                writers[[klass, kind]] ||= open_writer.call(path_for.call(klass, kind), columns)
                writers[[klass, kind]].first.call(columns.map { |column| values[column] })
              end
              row_counts[klass] += 1
              input['row_count'] += 1
            end
          end
          skipped = extractor.skipped
        end
      ensure
        writers.each_value { |_push, close| close.call }
      end

      skipped.each { |input| warn "Skipped #{input.compact.values.join(', ')}: no mapping matches it" }
      files = writers.keys.map do |klass, kind|
        { 'path' => path_for.call(klass, kind), 'klass' => klass, 'kind' => kind,
          'total_rows' => row_counts[klass], 'columns' => schema[klass][kind] }
      end
      metadata = { 'row_count' => row_counts.values.sum, 'files' => files }
      row_counts.each { |klass, count| metadata["row_count.#{klass}"] = count }
      pipes&.report_asset_materialization(metadata)

      { 'source' => source_path, 'mapping' => mapping_path, 'format' => format, 'inputs' => inputs,
        'skipped' => skipped, 'files' => files, 'row_count' => row_counts.values.sum,
        'versions' => { 'ndr_import' => NdrImport::VERSION, 'ruby' => RUBY_VERSION } }
    end
    puts JSON.pretty_generate(manifest)
  rescue StandardError => e
    abort(DagsterPipes.redacted_message(e))
  end
end
