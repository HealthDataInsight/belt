# The CLI equivalent of the browser preview, for calling this image as an orchestration step (e.g. a
# Dagster shell/pipes op) -- see Import for the import itself and the files it writes, and bin/import
# for the plain-CLI wrapper around this task. Named "import" rather than "transform" since a mapping
# can also just extract/reshape data, not always transform it. On success a JSON manifest of the
# inputs read and files written is printed to stdout -- the only thing this task prints there.
namespace :import do
  desc 'Run SOURCE through MAPPING and write FORMAT (csv/jsonl/parquet) files to OUTPUT_DIR (optional: DELIMITER)'
  task run: :environment do
    mapping_path = ENV.fetch('MAPPING') { abort('MAPPING=path/to/mapping.yml is required') }
    source_path = ENV.fetch('SOURCE') { abort('SOURCE=path/to/source_file is required') }
    output_dir = ENV.fetch('OUTPUT_DIR') { abort('OUTPUT_DIR=path/to/output_dir is required') }
    format = ENV.fetch('FORMAT') { abort('FORMAT=csv|jsonl|parquet is required') }
    abort("Unknown FORMAT #{format.inspect}, expected csv, jsonl or parquet") unless Import::FORMATS.include?(format)

    import = Import.new(mapping_path, source_path, output_dir, format, ENV['DELIMITER'].presence)
    # Each reporter is a no-op unless its env is set, wraps the run, and reports what it returns.
    OpenLineage.run(import) { DagsterPipes.run { import.run } }
    puts JSON.pretty_generate(import.manifest)
  rescue StandardError => e
    abort(DagsterPipes.redacted_message(e))
  end
end
