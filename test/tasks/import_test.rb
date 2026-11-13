require 'test_helper'

class ImportTaskTest < ActiveSupport::TestCase
  SEX_CODES_MAPPING = {
    'klass' => 'Patient', 'header_lines' => 1,
    'columns' => [{ 'column' => 'Sex', 'mappings' => [{ 'field' => 'sex', 'map' => { 'M' => '1', 'F' => '2' } }] }]
  }.freeze

  # Loads just this task, not Rails.application.load_tasks: a full `rails test` run has already loaded every
  # .rake file once (for test:prepare), and loading the gems' task files again redefines their constants.
  # The tests #execute the task rather than #invoke it, skipping its :environment prerequisite, since
  # test_helper has already booted the app.
  setup do
    require 'rake'
    load Rails.root.join('lib/tasks/import.rake') unless Rake::Task.task_defined?('import:run')
  end

  teardown do
    ENV.delete('MAPPING')
    ENV.delete('SOURCE')
    ENV.delete('OUTPUT')
    ENV.delete('DAGSTER_PIPES_CONTEXT')
    ENV.delete('DAGSTER_PIPES_MESSAGES')
  end

  test 'import:run writes the mapped source as CSV to OUTPUT' do
    with_import_files(SEX_CODES_MAPPING, "Sex\nF\nM\n") do |output_path|
      Rake::Task['import:run'].execute

      assert_equal "sex\n2\n1\n", File.read(output_path)
    end
  end

  test 'import:run writes the mapped source as JSONL to OUTPUT when it ends in .jsonl' do
    with_import_files(SEX_CODES_MAPPING, "Sex\nF\nM\n", '.jsonl') do |output_path|
      Rake::Task['import:run'].execute

      assert_equal "{\"sex\":\"2\"}\n{\"sex\":\"1\"}\n", File.read(output_path)
    end
  end

  test 'import:run writes the mapped source as Parquet to OUTPUT, and the raw source alongside, for .parquet' do
    with_import_files(SEX_CODES_MAPPING, "Sex\nF\nM\n", '.parquet') do |output_path|
      Rake::Task['import:run'].execute

      raw_path = output_path.sub(/\.parquet\z/, '.raw.parquet')
      assert_equal [{ 'sex' => '2' }, { 'sex' => '1' }], Parquet.each_row(output_path).to_a
      assert_equal [{ 'sex' => 'F' }, { 'sex' => 'M' }], Parquet.each_row(raw_path).to_a
    ensure
      FileUtils.rm_f(raw_path)
    end
  end

  test 'import:run maps the virtual :filename column onto every row' do
    mapping = {
      'klass' => 'Patient', 'header_lines' => 1,
      'columns' => [
        { 'column' => :filename, 'mappings' => [{ 'field' => 'source_blob' }] },
        { 'column' => 'Sex', 'mappings' => [{ 'field' => 'sex' }] }
      ]
    }

    with_import_files(mapping, "Sex\nF\nM\n") do |output_path, source_path|
      Rake::Task['import:run'].execute

      expected_filename = File.basename(source_path)
      assert_equal "source_blob,sex\n#{expected_filename},F\n#{expected_filename},M\n", File.read(output_path)
    end
  end

  test 'import:run reports row_count to Dagster Pipes when launched under it' do
    mapping = {
      'klass' => 'Patient', 'header_lines' => 1,
      'columns' => [{ 'column' => 'Sex', 'mappings' => [{ 'field' => 'sex' }] }]
    }

    with_import_files(mapping, "Sex\nF\nM\n") do
      Tempfile.create(['messages', '.jsonl']) do |messages_file|
        ENV['DAGSTER_PIPES_CONTEXT'] = encode_pipes_param({ 'data' => { 'asset_keys' => ['landing/patients'] } })
        ENV['DAGSTER_PIPES_MESSAGES'] = encode_pipes_param({ 'path' => messages_file.path })

        Rake::Task['import:run'].execute

        methods = File.readlines(messages_file.path).map { |line| JSON.parse(line)['method'] }
        assert_equal %w[opened report_asset_materialization closed], methods

        materialization = JSON.parse(File.readlines(messages_file.path)[1])['params']
        assert_equal({ 'type' => '__infer__', 'raw_value' => 2 }, materialization['metadata']['row_count'])
      end
    end
  end

  test 'import:run warns and defaults to CSV for an unrecognised OUTPUT extension' do
    mapping = {
      'klass' => 'Patient', 'header_lines' => 1,
      'columns' => [{ 'column' => 'Sex', 'mappings' => [{ 'field' => 'sex' }] }]
    }

    with_import_files(mapping, "Sex\nF\n", '.txt') do |output_path|
      assert_output(nil, /Unrecognised OUTPUT extension/) { Rake::Task['import:run'].execute }

      assert_equal "sex\nF\n", File.read(output_path)
    end
  end

  test 'import:run writes OUTPUT itself when every column shares one column-level klass' do
    mapping = {
      'header_lines' => 1,
      'columns' => [
        { 'column' => 'NHS', 'klass' => 'Patient', 'mappings' => [{ 'field' => 'nhsnumber' }] },
        { 'column' => 'Name', 'klass' => ['Patient'], 'mappings' => [{ 'field' => 'name' }] }
      ]
    }

    with_import_files(mapping, "NHS,Name\n123,Ann\n") do |output_path|
      Rake::Task['import:run'].execute

      assert_equal "nhsnumber,name\n123,Ann\n", File.read(output_path)
      assert_empty Dir["#{output_path.delete_suffix('.csv')}.*.csv"]
    end
  end

  private

  # Points MAPPING/SOURCE/OUTPUT at tempfiles holding the given mapping and source, for one run.
  def with_import_files(mapping, source, output_extension = '.csv')
    Tempfile.create(['mapping', '.yml']) do |mapping_file|
      mapping_file.write(YAML.dump(mapping))
      mapping_file.flush

      Tempfile.create(['source', '.csv']) do |source_file|
        source_file.write(source)
        source_file.flush

        Tempfile.create(['output', output_extension]) do |output_file|
          ENV['MAPPING'] = mapping_file.path
          ENV['SOURCE'] = source_file.path
          ENV['OUTPUT'] = output_file.path

          yield output_file.path, source_file.path
        end
      end
    end
  end

  def encode_pipes_param(value)
    Base64.strict_encode64(Zlib::Deflate.deflate(value.to_json))
  end

  test 'import:run writes one OUTPUT file per klass, shared by its #n instances, for a multi-klass mapping' do
    with_import_files(MULTI_KLASS_MAPPING, "NHS,Name,Test1,Test2\n123,Ann,5,7\n") do |output_path|
      Rake::Task['import:run'].execute

      base = output_path.delete_suffix('.csv')
      assert_equal "nhsnumber,name\n123,Ann\n", File.read("#{base}.patient.csv")
      assert_equal "nhsnumber,result\n123,5\n123,7\n", File.read("#{base}.test.csv")
      assert_equal %w[patient test], Dir["#{base}.*.csv"].map { |path| path.split('.')[-2] }.sort
    ensure
      FileUtils.rm_f(Dir["#{base}.*.csv"])
    end
  end

  test 'import:run names per-klass OUTPUT files by the snake_cased klass, as ndr_parquet does' do
    mapping = {
      'header_lines' => 1,
      'columns' => [
        { 'column' => 'NHS', 'klass' => 'PathologyKlass', 'mappings' => [{ 'field' => 'nhsnumber' }] },
        { 'column' => 'Code', 'klass' => 'Rtds::TreatmentKlass', 'mappings' => [{ 'field' => 'code' }] }
      ]
    }

    with_import_files(mapping, "NHS,Code\n123,X\n") do |output_path|
      Rake::Task['import:run'].execute

      base = output_path.delete_suffix('.csv')
      assert_equal %w[pathology_klass rtds_treatment_klass], Dir["#{base}.*.csv"].map { |path| path.split('.')[-2] }.sort
    ensure
      FileUtils.rm_f(Dir["#{base}.*.csv"])
    end
  end

  test 'import:run writes one Parquet file per klass, shared by its #n instances, for a multi-klass mapping' do
    with_import_files(MULTI_KLASS_MAPPING, "NHS,Name,Test1,Test2\n123,Ann,5,7\n456,,6,8\n", '.parquet') do |output_path|
      Rake::Task['import:run'].execute

      base = output_path.delete_suffix('.parquet')
      assert_equal [{ 'nhsnumber' => '123', 'name' => 'Ann' }, { 'nhsnumber' => '456', 'name' => nil }],
                   Parquet.each_row("#{base}.patient.parquet").to_a
      assert_equal(%w[5 7 6 8], Parquet.each_row("#{base}.test.parquet").pluck('result'))
      # Raw values are pre-mapping (blank stays ''), and #n instances share the union of their raw columns
      assert_equal [{ 'nhs' => '123', 'name' => 'Ann' }, { 'nhs' => '456', 'name' => '' }],
                   Parquet.each_row("#{base}.patient.raw.parquet").to_a
      assert_equal [{ 'nhs' => '123', 'test1' => '5', 'test2' => nil }, { 'nhs' => '123', 'test1' => nil, 'test2' => '7' },
                    { 'nhs' => '456', 'test1' => '6', 'test2' => nil }, { 'nhs' => '456', 'test1' => nil, 'test2' => '8' }],
                   Parquet.each_row("#{base}.test.raw.parquet").to_a
      assert_equal %w[patient.parquet patient.raw.parquet test.parquet test.raw.parquet],
                   Dir["#{base}.*.parquet"].map { |path| path.delete_prefix("#{base}.") }.sort
    ensure
      FileUtils.rm_f(Dir["#{base}.*.parquet"])
    end
  end
end
