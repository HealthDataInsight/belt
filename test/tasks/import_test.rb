require "test_helper"

class ImportTaskTest < ActiveSupport::TestCase
  setup do
    require "rake"
    Rails.application.load_tasks unless Rake::Task.task_defined?("import:run")
    Rake::Task["import:run"].reenable
  end

  teardown do
    ENV.delete("MAPPING")
    ENV.delete("SOURCE")
    ENV.delete("OUTPUT")
    ENV.delete("DAGSTER_PIPES_CONTEXT")
    ENV.delete("DAGSTER_PIPES_MESSAGES")
  end

  test "import:run writes the mapped source as CSV to OUTPUT" do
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

          Rake::Task["import:run"].invoke

          assert_equal "sex\n2\n1\n", File.read(output_file.path)
        end
      end
    end
  end

  test "import:run writes the mapped source as JSONL to OUTPUT when it ends in .jsonl" do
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

        Tempfile.create([ "output", ".jsonl" ]) do |output_file|
          ENV["MAPPING"] = mapping_file.path
          ENV["SOURCE"] = source_file.path
          ENV["OUTPUT"] = output_file.path

          Rake::Task["import:run"].invoke

          assert_equal "{\"sex\":\"2\"}\n{\"sex\":\"1\"}\n", File.read(output_file.path)
        end
      end
    end
  end

  test "import:run maps the virtual :filename column onto every row" do
    mapping = {
      "klass" => "Patient", "header_lines" => 1,
      "columns" => [
        { "column" => :filename, "mappings" => [ { "field" => "source_blob" } ] },
        { "column" => "Sex", "mappings" => [ { "field" => "sex" } ] }
      ]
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

          Rake::Task["import:run"].invoke

          expected_filename = File.basename(source_file.path)
          assert_equal "source_blob,sex\n#{expected_filename},F\n#{expected_filename},M\n", File.read(output_file.path)
        end
      end
    end
  end

  test "import:run reports row_count to Dagster Pipes when launched under it" do
    mapping = {
      "klass" => "Patient", "header_lines" => 1,
      "columns" => [ { "column" => "Sex", "mappings" => [ { "field" => "sex" } ] } ]
    }

    Tempfile.create([ "mapping", ".yml" ]) do |mapping_file|
      mapping_file.write(YAML.dump(mapping))
      mapping_file.flush

      Tempfile.create([ "source", ".csv" ]) do |source_file|
        source_file.write("Sex\nF\nM\n")
        source_file.flush

        Tempfile.create([ "output", ".csv" ]) do |output_file|
          Tempfile.create([ "messages", ".jsonl" ]) do |messages_file|
            ENV["MAPPING"] = mapping_file.path
            ENV["SOURCE"] = source_file.path
            ENV["OUTPUT"] = output_file.path
            ENV["DAGSTER_PIPES_CONTEXT"] = encode_pipes_param({ "data" => { "asset_keys" => [ "landing/patients" ] } })
            ENV["DAGSTER_PIPES_MESSAGES"] = encode_pipes_param({ "path" => messages_file.path })

            Rake::Task["import:run"].invoke

            methods = File.readlines(messages_file.path).map { |line| JSON.parse(line)["method"] }
            assert_equal %w[opened report_asset_materialization closed], methods

            materialization = JSON.parse(File.readlines(messages_file.path)[1])["params"]
            assert_equal({ "type" => "__infer__", "raw_value" => 2 }, materialization["metadata"]["row_count"])
          end
        end
      end
    end
  end

  test "import:run warns and defaults to CSV for an unrecognised OUTPUT extension" do
    mapping = {
      "klass" => "Patient", "header_lines" => 1,
      "columns" => [ { "column" => "Sex", "mappings" => [ { "field" => "sex" } ] } ]
    }

    Tempfile.create([ "mapping", ".yml" ]) do |mapping_file|
      mapping_file.write(YAML.dump(mapping))
      mapping_file.flush

      Tempfile.create([ "source", ".csv" ]) do |source_file|
        source_file.write("Sex\nF\n")
        source_file.flush

        Tempfile.create([ "output", ".txt" ]) do |output_file|
          ENV["MAPPING"] = mapping_file.path
          ENV["SOURCE"] = source_file.path
          ENV["OUTPUT"] = output_file.path

          assert_output(nil, /Unrecognised OUTPUT extension/) { Rake::Task["import:run"].invoke }

          assert_equal "sex\nF\n", File.read(output_file.path)
        end
      end
    end
  end

  private

  def encode_pipes_param(value)
    Base64.strict_encode64(Zlib::Deflate.deflate(value.to_json))
  end
end
