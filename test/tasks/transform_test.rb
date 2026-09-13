require "test_helper"

class TransformTaskTest < ActiveSupport::TestCase
  setup do
    Rails.application.load_tasks unless Rake::Task.task_defined?("transform:run")
    Rake::Task["transform:run"].reenable
  end

  teardown do
    ENV.delete("MAPPING")
    ENV.delete("SOURCE")
    ENV.delete("OUTPUT")
  end

  test "transform:run writes the mapped source as CSV to OUTPUT" do
    mapping = {
      "klass" => "Patient", "header_lines" => 1,
      "columns" => [ { "column" => "Sex", "mappings" => [ { "field" => "sex", "map" => { "M" => "1", "F" => "2" } } ] } ]
    }

    Tempfile.create([ "mapping", ".yml" ]) do |mapping_file|
      mapping_file.write(YAML.dump(mapping))
      mapping_file.flush

      Tempfile.create([ "source", ".csv" ]) do |source_file|
        source_file.write("Sex\nF\nM\n")
        source_file.flush

        Tempfile.create([ "output", ".csv" ]) do |output_file|
          ENV["MAPPING"] = mapping_file.path
          ENV["SOURCE"] = source_file.path
          ENV["OUTPUT"] = output_file.path

          Rake::Task["transform:run"].invoke

          assert_equal "sex\n2\n1\n", File.read(output_file.path)
        end
      end
    end
  end
end
