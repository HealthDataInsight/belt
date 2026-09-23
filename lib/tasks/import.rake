# Runs a real source file through a real ndr_import mapping file and streams the result as CSV or
# JSONL (based on OUTPUT's extension) -- the CLI equivalent of the browser preview, for calling this
# image as an orchestration step (e.g. a Dagster shell/pipes op). See bin/import for the plain-CLI
# wrapper around this task. Named "import" rather than "transform" since a mapping can also just
# extract/reshape data, not always transform it.
#
# Unlike the browser preview (MappingPreview, which slurps the whole source into a String for a
# textarea), this reads SOURCE via NdrImport::File::Registry -- the same Zip/SevenZip/Excel/Word/
# PDF/etc handlers the real ndr_import pipeline uses, auto-picked by file extension -- which hands
# back a lazy row enumerator instead of an in-memory array. Table#transform is run over it twice
# (once to collect the full column set, once to write rows), so at most one row is ever in memory
# at a time, however large SOURCE is.
namespace :import do
  desc 'Run SOURCE through MAPPING and write CSV/JSONL to OUTPUT (optional: DELIMITER)'
  task run: :environment do
    require 'csv'
    require 'json'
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

    DagsterPipes.run do |pipes|
      row_count = 0

      SourceUnpacker.each_real_path(source_path) do |real_path|
        _tablename, rows, = NdrImport::File::Registry.tables(real_path, nil,
                                                             'col_sep' => ENV['DELIMITER'].presence).first
        rows = filename_helper.filename_augmented_rows(table, rows, real_path)

        columns = []
        table.transform(rows) { |_klass, fields, _index| columns |= fields.except(:rawtext).keys }

        if File.extname(output_path).downcase == '.jsonl'
          File.open(output_path, 'w') do |out|
            table.transform(rows) do |_klass, fields, _index|
              out << "#{columns.index_with { |column| fields[column] }.to_json}\n"
              row_count += 1
            end
          end
        else
          warn('Unrecognised OUTPUT extension, defaulting to CSV') unless output_path.end_with?('.csv')

          CSV.open(output_path, 'w') do |out|
            out << columns
            table.transform(rows) do |_klass, fields, _index|
              out << columns.map { |column| fields[column] }
              row_count += 1
            end
          end
        end
      end

      pipes&.report_asset_materialization('row_count' => row_count)
    end
  rescue StandardError => e
    abort(e.message)
  end
end
