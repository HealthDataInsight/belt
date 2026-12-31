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
    # Lineage is opt-in, so an OPENLINEAGE_URL inherited from the caller's environment sends nothing on its
    # own: BELT_LINEAGE lists what to report, sqlglot (a file next to the outputs) and/or openlineage.
    lineages = ENV['BELT_LINEAGE'].to_s.split(',').map(&:strip).compact_blank
    unknown = lineages - %w[sqlglot openlineage]
    abort("Unknown BELT_LINEAGE #{unknown.join(', ')}, expected sqlglot and/or openlineage") if unknown.any?
    if lineages.include?('openlineage') && ENV['OPENLINEAGE_URL'].blank?
      abort('BELT_LINEAGE=openlineage needs OPENLINEAGE_URL')
    end

    # bin/import sets it empty when not given one. Not .presence: a tab counts as blank.
    delimiter = ENV.fetch('DELIMITER', '')
    import = Import.new(mapping_path, source_path, output_dir, format, (delimiter unless delimiter.empty?))
    # Each reporter wraps the run and reports what it returns. DagsterPipes is a no-op unless launched under it.
    run = -> { DagsterPipes.run { import.run } }
    lineages.include?('openlineage') ? Lineage::OpenLineage.run(import, &run) : run.call
    import.write_lineage if lineages.include?('sqlglot')
    puts JSON.pretty_generate(import.manifest)
  rescue StandardError => e
    abort(DagsterPipes.redacted_message(e))
  end
end
