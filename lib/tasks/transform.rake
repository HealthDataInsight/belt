# Runs a real source file through a real ndr_import mapping file and writes the result as CSV or
# JSONL (based on OUTPUT's extension) -- the CLI equivalent of the browser preview, for calling this
# image as an orchestration step (e.g. a Dagster shell/pipes op). See bin/transform for the
# plain-CLI wrapper around this task.
namespace :transform do
  desc "Transform SOURCE through MAPPING and write CSV/JSONL to OUTPUT (optional: DELIMITER)"
  task run: :environment do
    require "csv"
    require "json"

    mapping_path = ENV.fetch("MAPPING") { abort("MAPPING=path/to/mapping.yml is required") }
    source_path = ENV.fetch("SOURCE") { abort("SOURCE=path/to/source_file is required") }
    output_path = ENV.fetch("OUTPUT") { abort("OUTPUT=path/to/output.csv is required") }

    mapping = NdrImportMapping.normalize(YAML.unsafe_load_file(mapping_path))
    source = SourceUnpacker.read(source_path)
    result = MappingPreview.call(source: source, mapping: mapping, delimiter: ENV["DELIMITER"])
    abort(result.error) if result.error

    case File.extname(output_path).delete_prefix(".").downcase
    when "jsonl"
      output = result.rows.map { |row| result.columns.index_with { |column| row.fields[column] }.to_json }
                      .join("\n") << "\n"
    else
      warn("Unrecognised OUTPUT extension, defaulting to CSV") unless output_path.end_with?(".csv")
      output = CSV.generate do |out|
        out << result.columns
        result.rows.each { |row| out << result.columns.map { |column| row.fields[column] } }
      end
    end

    File.write(output_path, output)
  end
end
