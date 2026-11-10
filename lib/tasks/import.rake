# The CLI equivalent of the browser preview, for calling this image as an orchestration step (e.g. a
# Dagster shell/pipes op) -- see Import for the import itself, and bin/import for the plain-CLI
# wrapper around this task. Named "import" rather than "transform" since a mapping can also just
# extract/reshape data, not always transform it.
namespace :import do
  desc 'Run SOURCE through MAPPING and write CSV/JSONL to OUTPUT (optional: DELIMITER)'
  task run: :environment do
    mapping_path = ENV.fetch('MAPPING') { abort('MAPPING=path/to/mapping.yml is required') }
    source_path = ENV.fetch('SOURCE') { abort('SOURCE=path/to/source_file is required') }
    output_path = ENV.fetch('OUTPUT') { abort('OUTPUT=path/to/output.csv is required') }

    import = Import.new(mapping_path, source_path, output_path, ENV['DELIMITER'].presence)
    # Each reporter is a no-op unless its env is set, wraps the run, and reports what it returns.
    OpenLineage.run(import) { DagsterPipes.run { import.run } }
  rescue StandardError => e
    abort(e.message)
  end
end
