require 'test_helper'

class ImportTaskTest < ActiveSupport::TestCase
  SEX_CODES_MAPPING = {
    'klass' => 'Patient', 'header_lines' => 1,
    'columns' => [{ 'column' => 'Sex', 'mappings' => [{ 'field' => 'sex', 'map' => { 'M' => '1', 'F' => '2' } }] }]
  }.freeze

  NAMESPACED_MAPPING = {
    'header_lines' => 1,
    'columns' => [
      { 'column' => 'NHS', 'klass' => 'PathologyKlass', 'mappings' => [{ 'field' => 'nhsnumber' }] },
      { 'column' => 'Code', 'klass' => 'Rtds::TreatmentKlass', 'mappings' => [{ 'field' => 'code' }] }
    ]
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
    %w[MAPPING SOURCE OUTPUT_DIR FORMAT DELIMITER BELT_LINEAGE OPENLINEAGE_URL DAGSTER_PIPES_CONTEXT DAGSTER_PIPES_MESSAGES].each { |name| ENV.delete(name) }
  end

  %w[csv jsonl parquet].each do |format|
    test "import:run writes mapped and raw #{format} files for a single-klass mapping" do
      with_import_files(SEX_CODES_MAPPING, "Sex\nF\nM\n", format) do |output_dir, source_name|
        manifest = run_import

        assert_equal [{ 'sex' => '2' }, { 'sex' => '1' }],
                     read_rows("#{output_dir}/#{source_name}.patient.mapped.#{format}", format)
        assert_equal [{ 'sex' => 'F' }, { 'sex' => 'M' }],
                     read_rows("#{output_dir}/#{source_name}.patient.raw.#{format}", format)
        assert_equal %W[patient.mapped.#{format} patient.raw.#{format}], output_files(output_dir, source_name)
        assert_equal(manifest['files'].pluck('path'), %w[mapped raw].map do |kind|
          "#{output_dir}/#{source_name}.patient.#{kind}.#{format}"
        end)
      end
    end

    test "import:run writes one pair of #{format} files per klass, shared by its #n instances" do
      with_import_files(MULTI_KLASS_MAPPING, "NHS,Name,Test1,Test2\n123,Ann,5,7\n456,,6,8\n", format) do |output_dir, source_name|
        run_import

        base = "#{output_dir}/#{source_name}"
        assert_equal [{ 'nhsnumber' => '123', 'name' => 'Ann' }, { 'nhsnumber' => '456', 'name' => nil }],
                     read_rows("#{base}.patient.mapped.#{format}", format)
        assert_equal(%w[5 7 6 8], read_rows("#{base}.test.mapped.#{format}", format).pluck('result'))
        # Raw values are pre-mapping (blank stays ''), and #n instances share the union of their raw columns
        assert_equal [{ 'nhs' => '123', 'name' => 'Ann' }, { 'nhs' => '456', 'name' => '' }],
                     read_rows("#{base}.patient.raw.#{format}", format)
        assert_equal [{ 'nhs' => '123', 'test1' => '5', 'test2' => nil }, { 'nhs' => '123', 'test1' => nil, 'test2' => '7' },
                      { 'nhs' => '456', 'test1' => '6', 'test2' => nil }, { 'nhs' => '456', 'test1' => nil, 'test2' => '8' }],
                     read_rows("#{base}.test.raw.#{format}", format)
        assert_equal %W[patient.mapped.#{format} patient.raw.#{format} test.mapped.#{format} test.raw.#{format}],
                     output_files(output_dir, source_name)
      end
    end

    test "import:run flattens namespaced klasses into #{format} file names" do
      with_import_files(NAMESPACED_MAPPING, "NHS,Code\n123,X\n", format) do |output_dir, source_name|
        run_import

        assert_equal %W[pathology_klass.mapped.#{format} pathology_klass.raw.#{format}
                        rtds_treatment_klass.mapped.#{format} rtds_treatment_klass.raw.#{format}],
                     output_files(output_dir, source_name)
      end
    end

    test "import:run writes every mapped #{format} column in mapping order, even one blank in every row" do
      mapping = SEX_CODES_MAPPING.merge('columns' => [
                                          { 'column' => 'Name', 'mappings' => [{ 'field' => 'name' }] },
                                          *SEX_CODES_MAPPING['columns']
                                        ])

      with_import_files(mapping, "Name,Sex\n,F\n", format) do |output_dir, source_name|
        manifest = run_import

        assert_equal [{ 'name' => nil, 'sex' => '2' }], read_rows("#{output_dir}/#{source_name}.patient.mapped.#{format}", format)
        assert_equal [%w[name sex], %w[name sex]], manifest['files'].pluck('columns')
      end
    end

    test "import:run reads the source once for #{format}, however many files it writes" do
      with_import_files(MULTI_KLASS_MAPPING, "NHS,Name,Test1,Test2\n123,Ann,5,7\n", format) do
        reads = 0 # passes ndr_import's CSV reader makes over the source
        trace = TracePoint.new(:call) { |tp| reads += 1 if tp.method_id == :delimited_rows }
        manifest = trace.enable { run_import }

        assert_equal 4, manifest['files'].size
        assert_equal 1, reads
      end
    end
  end

  test 'import:run prints a JSON manifest of the files it wrote to stdout' do
    with_import_files(MULTI_KLASS_MAPPING, "NHS,Name,Test1,Test2\n123,Ann,5,7\n") do |output_dir, source_name|
      manifest = run_import

      assert_equal ENV.fetch('SOURCE'), manifest['source']
      assert_equal ENV.fetch('MAPPING'), manifest['mapping']
      assert_equal 'csv', manifest['format']
      assert_equal 3, manifest['row_count']
      assert_equal({ 'ndr_import' => NdrImport::VERSION, 'ruby' => RUBY_VERSION }, manifest['versions'])
      assert_equal [{ 'file' => 'source_data.csv', 'table' => nil, 'mapping' => 0, 'row_count' => 3 }], manifest['inputs']
      assert_empty manifest['skipped']
      assert_equal [
        { 'path' => "#{output_dir}/#{source_name}.patient.mapped.csv", 'klass' => 'Patient', 'kind' => 'mapped',
          'total_rows' => 1, 'columns' => %w[nhsnumber name] },
        { 'path' => "#{output_dir}/#{source_name}.patient.raw.csv", 'klass' => 'Patient', 'kind' => 'raw',
          'total_rows' => 1, 'columns' => %w[nhs name] },
        { 'path' => "#{output_dir}/#{source_name}.test.mapped.csv", 'klass' => 'Test', 'kind' => 'mapped',
          'total_rows' => 2, 'columns' => %w[nhsnumber result] },
        { 'path' => "#{output_dir}/#{source_name}.test.raw.csv", 'klass' => 'Test', 'kind' => 'raw',
          'total_rows' => 2, 'columns' => %w[nhs test1 test2] }
      ], manifest['files']
      assert_nil manifest['lineage'] # opt-in: no BELT_LINEAGE, no lineage file
      assert_equal 4, Dir.children(output_dir).size
    end
  end

  test 'import:run writes sqlglot lineage for each mapped file next to them when BELT_LINEAGE=sqlglot' do
    with_import_files(MULTI_KLASS_MAPPING, "NHS,Name,Test1,Test2\n123,Ann,5,7\n") do |output_dir, source_name|
      ENV['BELT_LINEAGE'] = 'sqlglot'
      manifest = run_import

      assert_equal "#{output_dir}/#{source_name}.lineage.json", manifest['lineage']
      assert_equal({ 'belt.mapping.patient' => 'SELECT "NHS" AS "nhsnumber", "Name" AS "name" FROM belt_source.mapping.mapping',
                     'belt.mapping.test' => 'SELECT "NHS" AS "nhsnumber", BELT_MERGE("Test1", "Test2") AS "result" ' \
                                            'FROM belt_source.mapping.mapping' },
                   JSON.parse(File.read(manifest['lineage'])))
    end
  end

  { 'sqlglot,yes' => %r{Unknown BELT_LINEAGE yes, expected sqlglot and/or openlineage},
    'openlineage' => /BELT_LINEAGE=openlineage needs OPENLINEAGE_URL/ }.each do |lineage, message|
    test "import:run aborts on BELT_LINEAGE=#{lineage} (no OPENLINEAGE_URL), writing nothing" do
      with_import_files(SEX_CODES_MAPPING, "Sex\nF\n") do |output_dir|
        ENV['BELT_LINEAGE'] = lineage
        error = nil
        assert_output('', message) { error = assert_raises(SystemExit) { Rake::Task['import:run'].execute } }

        assert_not error.success?
        assert_empty Dir.children(output_dir)
      end
    end
  end

  # Nothing listens on port 1, so an attempt to send shows up as OpenLineage's "couldn't send" warning.
  { nil => false, 'openlineage' => true, ' sqlglot , openlineage ' => true }.each do |lineage, sends|
    test "import:run #{sends ? 'sends' : 'does not send'} OpenLineage events with OPENLINEAGE_URL and BELT_LINEAGE=#{lineage.inspect}" do
      with_import_files(SEX_CODES_MAPPING, "Sex\nF\n") do |_output_dir|
        ENV['OPENLINEAGE_URL'] = 'http://127.0.0.1:1' # DevSkim: ignore DS162092
        ENV['BELT_LINEAGE'] = lineage
        stdout, stderr = capture_io { Rake::Task['import:run'].execute }

        assert_equal sends, stderr.include?("OpenLineage: couldn't send START event")
        assert_equal lineage.to_s.include?('sqlglot'), JSON.parse(stdout)['lineage'].present?
      end
    end
  end

  test 'import:run merges every table of a mapping file and every file of an archive into one file per klass' do
    mapping = [
      { 'klass' => 'Patient', 'header_lines' => 1, 'filename_pattern' => /\Apatients_a/,
        'columns' => [{ 'column' => 'NHS', 'mappings' => [{ 'field' => 'nhsnumber' }] }] },
      { 'klass' => 'Patient', 'header_lines' => 1, 'filename_pattern' => /\Apatients_b/,
        'columns' => [{ 'column' => 'ID', 'mappings' => [{ 'field' => 'nhsnumber' }] },
                      { 'column' => 'Sex', 'mappings' => [{ 'field' => 'sex' }] }] }
    ]
    archive = Zip::OutputStream.write_buffer do |zip|
      { 'patients_a.csv' => "NHS\n123\n", 'patients_b.csv' => "ID,Sex\n456,F\n", 'notes.txt' => "hello\n" }.each do |name, body|
        zip.put_next_entry(name)
        zip.write(body)
      end
    end

    with_import_files(mapping, archive.string, source_filename: 'batch.zip') do |output_dir|
      stdout, stderr = capture_io { Rake::Task['import:run'].execute }
      manifest = JSON.parse(stdout)

      assert_equal [{ 'nhsnumber' => '123', 'sex' => nil }, { 'nhsnumber' => '456', 'sex' => 'F' }],
                   read_rows("#{output_dir}/batch.patient.mapped.csv", 'csv')
      assert_equal "nhs,id,sex\n123,,\n,456,F\n", File.read("#{output_dir}/batch.patient.raw.csv")
      assert_equal [{ 'file' => 'patients_a.csv', 'table' => nil, 'mapping' => 0, 'row_count' => 1 },
                    { 'file' => 'patients_b.csv', 'table' => nil, 'mapping' => 1, 'row_count' => 1 }], manifest['inputs']
      assert_equal [{ 'file' => 'notes.txt', 'table' => nil }], manifest['skipped']
      assert_match(/Skipped notes\.txt: no mapping matches it/, stderr)
    end
  end

  test 'import:run reads every sheet of a workbook that the mapping matches, and reports the others' do
    workbook = file_fixture('two_sheets.xlsx').binread
    mapping = SEX_CODES_MAPPING.merge('columns' => [{ 'column' => 'NHS', 'mappings' => [{ 'field' => 'nhsnumber' }] },
                                                    *SEX_CODES_MAPPING['columns']])

    with_import_files(mapping, workbook, source_filename: 'two_sheets.xlsx') do |output_dir, source_name|
      manifest = run_import

      assert_equal [{ 'nhsnumber' => '123', 'sex' => '2' }, { 'nhsnumber' => '456', 'sex' => '1' }],
                   read_rows("#{output_dir}/#{source_name}.patient.mapped.csv", 'csv')
      assert_equal(%w[Patients More], manifest['inputs'].pluck('table'))
    end

    with_import_files(mapping.merge('tablename_pattern' => /\APatients\z/), workbook,
                      source_filename: 'two_sheets.xlsx') do |output_dir, source_name|
      manifest = run_import

      assert_equal(%w[123], read_rows("#{output_dir}/#{source_name}.patient.mapped.csv", 'csv').pluck('nhsnumber'))
      assert_equal [{ 'file' => 'two_sheets.xlsx', 'table' => 'More' }], manifest['skipped']
    end
  end

  test 'import:run fails on a record field that is not in the mapping schema' do
    # A regexp column's raw name is only known from the source's header, so without a rawtext_name
    # its raw value has no column.
    mapping = { 'klass' => 'Patient', 'header_lines' => 1,
                'columns' => [{ 'column' => /\Asex\z/i, 'mappings' => [{ 'field' => 'sex' }] }] }

    with_import_files(mapping, "Sex\nF\n") do
      stdout, stderr = capture_io { assert_raises(SystemExit) { Rake::Task['import:run'].execute } }

      assert_empty stdout
      assert_match(/RuntimeError at .*import\.rb/, stderr)
    end
  end

  test 'import:run fails, instead of hanging, when a Parquet file cannot be written' do
    rows = "Sex\n#{"F\n" * 2000}" # more rows than a Parquet writer's queue holds
    with_import_files(SEX_CODES_MAPPING, rows, 'parquet') do |output_dir, source_name|
      Dir.mkdir("#{output_dir}/#{source_name}.patient.mapped.parquet")

      stdout, = capture_io { assert_raises(SystemExit) { Timeout.timeout(30) { Rake::Task['import:run'].execute } } }
      assert_empty stdout
    end
  end

  { 'a pipe' => '|', 'a tab' => "\t" }.each do |name, delimiter|
    test "import:run takes DELIMITER, #{name}, for a table with no delimiter of its own" do
      with_import_files(SEX_CODES_MAPPING.merge('columns' => [{ 'column' => 'NHS', 'mappings' => [{ 'field' => 'nhsnumber' }] },
                                                              *SEX_CODES_MAPPING['columns']]), "NHS#{delimiter}Sex\n123#{delimiter}F\n") do |output_dir, source_name|
        ENV['DELIMITER'] = delimiter
        run_import

        assert_equal "nhsnumber,sex\n123,2\n", File.read("#{output_dir}/#{source_name}.patient.mapped.csv")
      end
    end
  end

  test 'import:run aborts on an unknown FORMAT, writing nothing' do
    with_import_files(SEX_CODES_MAPPING, "Sex\nF\n", 'txt') do |output_dir|
      error = nil
      assert_output('', /Unknown FORMAT "txt"/) { error = assert_raises(SystemExit) { Rake::Task['import:run'].execute } }

      assert_not error.success?
      assert_empty Dir.children(output_dir)
    end
  end

  test 'import:run refuses array: true fields for FORMAT=csv, writing nothing' do
    mapping = { 'klass' => 'Patient', 'header_lines' => 1,
                'columns' => [{ 'column' => 'Sex', 'mappings' => [{ 'field' => 'sex', 'array' => true }] }] }

    with_import_files(mapping, "Sex\nF\n") do |output_dir|
      assert_raises(ArgumentError, match: /FORMAT=csv cannot write array fields/) do
        Import.new(ENV.fetch('MAPPING'), ENV.fetch('SOURCE'), output_dir, 'csv')
      end
      capture_io { assert_raises(SystemExit) { Rake::Task['import:run'].execute } }
      assert_empty Dir.children(output_dir)
    end
  end

  test 'import:run keeps a bad source value out of stderr and the Dagster Pipes exception' do
    mapping = {
      'klass' => 'Patient', 'header_lines' => 1,
      'columns' => [{ 'column' => 'DOB', 'mappings' => [{ 'field' => 'dob', 'format' => 'yyyymmdd' }] }]
    }

    with_import_files(mapping, "DOB\n19701345\n") do
      with_pipes_messages do |messages_file|
        _stdout, stderr = capture_io { assert_raises(SystemExit) { Rake::Task['import:run'].execute } }

        exception = JSON.parse(File.readlines(messages_file.path).last)['params']['exception']
        assert_equal 'ArgumentError', exception['name']
        assert_match(/ArgumentError at .* \(message redacted/, stderr)
        assert_not_includes stderr, '19701345'
        assert_not_includes exception.to_json, '19701345'
      end
    end
  end

  test 'import:run creates OUTPUT_DIR if it does not exist' do
    with_import_files(SEX_CODES_MAPPING, "Sex\nF\n") do |output_dir, source_name|
      ENV['OUTPUT_DIR'] = "#{output_dir}/nested/out"
      run_import

      assert_equal %w[patient.mapped.csv patient.raw.csv], output_files(ENV.fetch('OUTPUT_DIR'), source_name)
    end
  end

  test 'import:run writes array: true fields as lists, mapped and raw, on one row per record or section' do
    mapping = YAML.safe_load_file(Rails.root.join('examples/05_xml_arrays.yml'))
    source = Rails.root.join('examples/05_xml_arrays.xml').read

    with_import_files(mapping, source, 'jsonl', source_filename: 'cosd.xml') do |output_dir, source_name|
      run_import

      read = ->(name) { read_rows("#{output_dir}/#{source_name}.#{name}.jsonl", 'jsonl') }
      assert_equal [{ 'id' => 'REC-1', 'planned' => %w[01 02 05] }, { 'id' => 'REC-2', 'planned' => %w[06] }],
                   read.call('cosd_record.mapped')
      assert_equal [{ 'id' => 'REC-1', 'plannedcancertreatmenttype' => %w[01 02 05] },
                    { 'id' => 'REC-2', 'plannedcancertreatmenttype' => %w[06] }], read.call('cosd_record.raw')
      assert_equal [{ 'id' => 'REC-1', 'start' => '2024-02-01', 'surgeon' => %w[C111] },
                    { 'id' => 'REC-1', 'start' => '2024-03-01', 'surgeon' => %w[C222 C333 C444] },
                    { 'id' => 'REC-2', 'start' => '2024-04-01', 'surgeon' => %w[C555 C666] }], read.call('cosd_treatment.mapped')
      assert_equal read.call('cosd_treatment.mapped'), read.call('cosd_treatment.raw')
    end
  end

  test 'import:run writes array: true fields as list<string> Parquet columns, mapped and raw' do
    mapping = YAML.safe_load_file(Rails.root.join('examples/05_xml_arrays.yml'))
    source = Rails.root.join('examples/05_xml_arrays.xml').read

    with_import_files(mapping, source, 'parquet', source_filename: 'cosd.xml') do |output_dir, source_name|
      manifest = run_import

      path = ->(name) { "#{output_dir}/#{source_name}.#{name}.parquet" }
      assert_equal [{ 'id' => 'REC-1', 'planned' => %w[01 02 05] }, { 'id' => 'REC-2', 'planned' => %w[06] }],
                   read_rows(path.call('cosd_record.mapped'), 'parquet')
      assert_equal [{ 'id' => 'REC-1', 'start' => '2024-02-01', 'surgeon' => %w[C111] },
                    { 'id' => 'REC-1', 'start' => '2024-03-01', 'surgeon' => %w[C222 C333 C444] },
                    { 'id' => 'REC-2', 'start' => '2024-04-01', 'surgeon' => %w[C555 C666] }],
                   read_rows(path.call('cosd_treatment.raw'), 'parquet')
      types = ->(name) { Parquet.metadata(path.call(name))['schema']['fields'].to_h { [_1['name'], _1['logical_type']['type']] } }
      assert_equal({ 'id' => 'String', 'planned' => 'List' }, types.call('cosd_record.mapped'))
      assert_equal({ 'id' => 'String', 'plannedcancertreatmenttype' => 'List' }, types.call('cosd_record.raw'))
      # An array field keeps its own name, so the schema check (and the manifest) knows it.
      assert_equal %w[id planned], manifest['files'].find { _1['path'] == path.call('cosd_record.mapped') }['columns']
    end
  end

  # examples/06_xml_list_of_records: four books, each with two lists of records.
  # - author: a role (an attribute) and a name (the text). A role is missing at the start, middle and
  #   end of a book's list, one author has only a role, and the last book has only one author.
  # - category: an id and a name, each a child element. One category has no name, and the last book
  #   has no categories.
  BOOKS = [
    { 'title' => 'Book One',
      'author' => [{ 'role' => nil, 'name' => 'Ann' }, { 'role' => 'editor', 'name' => 'Bob' }],
      'category' => [{ 'id' => '1', 'name' => 'Fiction' }] },
    { 'title' => 'Book Two',
      'author' => [{ 'role' => 'writer', 'name' => 'Cat' }, { 'role' => nil, 'name' => 'Dan' }, { 'role' => 'editor', 'name' => 'Eve' }],
      'category' => [{ 'id' => '1', 'name' => 'Fiction' }, { 'id' => '3', 'name' => 'Science Fiction' }] },
    { 'title' => 'Book Three',
      'author' => [{ 'role' => 'writer', 'name' => 'Fay' }, { 'role' => 'illustrator', 'name' => nil }, { 'role' => nil, 'name' => 'Gus' }],
      'category' => [{ 'id' => '2', 'name' => nil }] },
    { 'title' => 'Book Four', 'author' => [{ 'role' => 'writer', 'name' => 'Hal' }], 'category' => nil }
  ].freeze

  # Raw values are kept per source column: author's two columns share one, so it's records; a
  # category's id and name are columns of their own, so each is a list of strings.
  BOOKS_RAW = BOOKS.map do |book|
    categories = book['category']
    book.except('category').merge('id' => categories&.pluck('id'), 'name' => categories&.pluck('name')&.compact.presence)
  end.freeze

  test 'import:run writes array: { part: } fields as lists of records, a record per element, mapped and raw' do
    mapping = YAML.safe_load_file(Rails.root.join('examples/06_xml_list_of_records.yml'))
    source = Rails.root.join('examples/06_xml_list_of_records.xml').read

    with_import_files(mapping, source, 'jsonl', source_filename: 'books.xml') do |output_dir, source_name|
      run_import

      assert_equal BOOKS, read_rows("#{output_dir}/#{source_name}.book.mapped.jsonl", 'jsonl')
      assert_equal BOOKS_RAW, read_rows("#{output_dir}/#{source_name}.book.raw.jsonl", 'jsonl')
    end
  end

  test 'import:run writes array: { part: } fields as list<struct> Parquet columns, mapped and raw' do
    mapping = YAML.safe_load_file(Rails.root.join('examples/06_xml_list_of_records.yml'))
    source = Rails.root.join('examples/06_xml_list_of_records.xml').read

    with_import_files(mapping, source, 'parquet', source_filename: 'books.xml') do |output_dir, source_name|
      run_import

      path = ->(kind) { "#{output_dir}/#{source_name}.book.#{kind}.parquet" }
      assert_equal BOOKS, read_rows(path.call('mapped'), 'parquet')
      assert_equal BOOKS_RAW, read_rows(path.call('raw'), 'parquet')
      types = ->(kind) { Parquet.metadata(path.call(kind))['schema']['fields'].to_h { [_1['name'], _1.dig('logical_type', 'type')] } }
      assert_equal({ 'title' => 'String', 'author' => 'List', 'category' => 'List' }, types.call('mapped'))
      assert_equal({ 'title' => 'String', 'author' => 'List', 'id' => 'List', 'name' => 'List' }, types.call('raw'))
    end
  end

  test 'import:run writes array: { part: } fields inside a repeated section, a list per section' do
    mapping = {
      'xml_record_xpath' => 'Book',
      'columns' => [
        { 'column' => 'Year', 'klass' => 'Edition', 'xml_cell' => { 'relative_path' => 'Edition' },
          'mappings' => [{ 'field' => 'year' }] },
        { 'column' => 'Author', 'klass' => 'Edition',
          'xml_cell' => { 'relative_path' => 'Edition', 'attribute' => 'role', 'klass_section' => 'Edition' },
          'mappings' => [{ 'field' => 'author', 'array' => { 'part' => 'role' } }] },
        { 'column' => 'Author', 'klass' => 'Edition', 'xml_cell' => { 'relative_path' => 'Edition', 'klass_section' => 'Edition' },
          'mappings' => [{ 'field' => 'author', 'array' => { 'part' => 'name' } }] }
      ]
    }
    source = '<Books><Book>' \
             '<Edition><Year>2001</Year><Author role="writer">Ann</Author><Author>Bob</Author></Edition>' \
             '<Edition><Year>2005</Year><Author role="editor">Cat</Author></Edition>' \
             '</Book></Books>'

    with_import_files(mapping, source, 'jsonl', source_filename: 'books.xml') do |output_dir, source_name|
      run_import

      assert_equal [{ 'year' => '2001', 'author' => [{ 'role' => 'writer', 'name' => 'Ann' }, { 'role' => nil, 'name' => 'Bob' }] },
                    { 'year' => '2005', 'author' => [{ 'role' => 'editor', 'name' => 'Cat' }] }],
                   read_rows("#{output_dir}/#{source_name}.edition.mapped.jsonl", 'jsonl')
    end
  end

  test 'import:run lists an attribute only some repeats have once per element that has it' do
    mapping = { 'klass' => 'Book', 'xml_record_xpath' => 'Book',
                'columns' => [{ 'column' => 'Tag', 'xml_cell' => { 'attribute' => 'lang' }, 'mappings' => [{ 'field' => 'lang', 'array' => true }] },
                              { 'column' => 'Tag', 'mappings' => [{ 'field' => 'tag', 'array' => true }] }] }

    with_import_files(mapping, '<Books><Book><Tag lang="en">a</Tag><Tag>b</Tag></Book></Books>', 'jsonl', source_filename: 'books.xml') do |output_dir, source_name|
      run_import

      assert_equal [{ 'lang' => %w[en], 'tag' => %w[a b] }], read_rows("#{output_dir}/#{source_name}.book.mapped.jsonl", 'jsonl')
    end
  end

  test "import:run reads a repeated element's text beside its attributes, and still lets a mapping leave the text out" do
    cell = { 'relative_path' => 'Edition', 'klass_section' => 'Edition' }
    columns = [{ 'column' => 'Author', 'klass' => 'Edition', 'xml_cell' => cell.merge('attribute' => 'role'), 'mappings' => [{ 'field' => 'role' }] },
               { 'column' => 'Author', 'klass' => 'Edition', 'xml_cell' => cell, 'mappings' => [{ 'field' => 'name' }] }]
    source = '<Books><Book>' \
             '<Edition><Author role="writer">Ann</Author></Edition><Edition><Author role="editor">Bob</Author></Edition>' \
             '</Book></Books>'

    with_import_files({ 'xml_record_xpath' => 'Book', 'columns' => columns }, source, 'jsonl', source_filename: 'books.xml') do |output_dir, source_name|
      run_import

      assert_equal [{ 'role' => 'writer', 'name' => 'Ann' }, { 'role' => 'editor', 'name' => 'Bob' }],
                   read_rows("#{output_dir}/#{source_name}.edition.mapped.jsonl", 'jsonl')
    end

    with_import_files({ 'xml_record_xpath' => 'Book', 'columns' => columns.first(1) }, source, 'jsonl', source_filename: 'books.xml') do |output_dir, source_name|
      run_import

      assert_equal [{ 'role' => 'writer' }, { 'role' => 'editor' }], read_rows("#{output_dir}/#{source_name}.edition.mapped.jsonl", 'jsonl')
    end
  end

  test 'import:run writes list columns only for array: true fields, in Parquet' do
    mapping = { 'klass' => 'Patient', 'xml_record_xpath' => 'r',
                'columns' => [{ 'column' => 'code', 'mappings' => [{ 'field' => 'code' }] },
                              { 'column' => 'v', 'mappings' => [{ 'field' => 'v', 'array' => true }] }] }

    with_import_files(mapping, '<x><r><code>a</code><v>1</v><v>2</v></r></x>', 'parquet', source_filename: 's.xml') do |output_dir, source_name|
      run_import

      assert_equal [{ 'code' => 'a', 'v' => %w[1 2] }], read_rows("#{output_dir}/#{source_name}.patient.mapped.parquet", 'parquet')
      assert_equal [{ 'code' => 'a', 'v' => %w[1 2] }], read_rows("#{output_dir}/#{source_name}.patient.raw.parquet", 'parquet')
    end
  end

  # Two records: one with two treatments, a repeated section, and one with none.
  SHARED_SOURCE = '<x><r><Id>A</Id><Treatment><Start>1</Start></Treatment><Treatment><Start>2</Start></Treatment></r>' \
                  '<r><Id>B</Id></r></x>'.freeze
  SHARED_MAPPING = {
    'xml_record_xpath' => 'r', 'shared_klass' => 'Linkage',
    'columns' => [
      { 'column' => 'Id', 'klass' => 'Linkage', 'mappings' => [{ 'field' => 'record_id' }] },
      { 'column' => 'Start', 'klass' => 'Treatment',
        'xml_cell' => { 'relative_path' => 'Treatment', 'klass_section' => 'Treatment' },
        'mappings' => [{ 'field' => 'start' }] }
    ]
  }.freeze

  test 'import:run writes a row per element repeated directly in an XML record, its raw value under the raw name' do
    mapping = { 'xml_record_xpath' => 'Book', 'columns' => [{ 'column' => 'Author', 'klass' => 'Author', 'mappings' => [{ 'field' => 'name' }] }] }
    source = '<Books><Book><Author>Ann</Author><Author>Bob</Author></Book></Books>'

    with_import_files(mapping, source, 'jsonl', source_filename: 'b.xml') do |output_dir, source_name|
      run_import

      read = ->(name) { read_rows("#{output_dir}/#{source_name}.#{name}.jsonl", 'jsonl') }
      assert_equal [{ 'name' => 'Ann' }, { 'name' => 'Bob' }], read.call('author.mapped')
      assert_equal [{ 'author' => 'Ann' }, { 'author' => 'Bob' }], read.call('author.raw')
    end
  end

  test 'import:run writes no row for a klass an XML record has no element for' do
    mapping = SHARED_MAPPING.except('shared_klass').merge('columns' => SHARED_MAPPING['columns'].map { _1.merge('klass' => _1['klass'].sub('Linkage', 'Record')) })

    with_import_files(mapping, SHARED_SOURCE, 'jsonl', source_filename: 's.xml') do |output_dir, source_name|
      run_import

      assert_equal [{ 'start' => '1' }, { 'start' => '2' }], read_rows("#{output_dir}/#{source_name}.treatment.mapped.jsonl", 'jsonl')
    end
  end

  test "import:run writes an XML table's shared_klass once per record, and copies it into every other klass's rows" do
    with_import_files(SHARED_MAPPING, SHARED_SOURCE, 'jsonl', source_filename: 's.xml') do |output_dir, source_name|
      manifest = run_import

      read = ->(name) { read_rows("#{output_dir}/#{source_name}.#{name}.jsonl", 'jsonl') }
      assert_equal [{ 'record_id' => 'A' }, { 'record_id' => 'B' }], read.call('linkage.mapped')
      assert_equal [{ 'record_id' => 'A', 'start' => '1' }, { 'record_id' => 'A', 'start' => '2' }], read.call('treatment.mapped')
      assert_equal [{ 'id' => 'A', 'start' => '1' }, { 'id' => 'A', 'start' => '2' }], read.call('treatment.raw')
      assert_equal 'SELECT "Id" AS "record_id", "Start" AS "start" FROM belt_source.mapping.mapping',
                   Lineage::Sqlglot.queries(Import.new(ENV.fetch('MAPPING'), ENV.fetch('SOURCE'), output_dir, 'jsonl'))['Treatment'].last
      assert_equal 4, manifest['row_count']
    end
  end

  test 'import:run gives a book and its chapters the same row_identifier, in examples/07_xml_row_identifier' do
    mapping = YAML.safe_load_file(Rails.root.join('examples/07_xml_row_identifier.yml'))
    source = Rails.root.join('examples/07_xml_row_identifier.xml').read

    with_import_files(mapping, source, 'jsonl', source_filename: 'books.xml') do |output_dir, source_name|
      run_import

      books = read_rows("#{output_dir}/#{source_name}.book.mapped.jsonl", 'jsonl')
      chapters = read_rows("#{output_dir}/#{source_name}.chapter.mapped.jsonl", 'jsonl')
      book_one, book_two = books.pluck('row_identifier')
      assert_equal [{ 'title' => 'Book One', 'row_identifier' => book_one }, { 'title' => 'Book Two', 'row_identifier' => book_two }], books
      assert_equal [{ 'number' => '1', 'heading' => 'Beginnings', 'row_identifier' => book_one },
                    { 'number' => '2', 'heading' => 'Endings', 'row_identifier' => book_one },
                    { 'number' => '1', 'heading' => 'Prologue', 'row_identifier' => book_two }], chapters
      assert_match(/\A\h{8}-\h{4}-7\h{3}-[89ab]\h{3}-\h{12}\z/, book_one)
      refute_equal book_one, book_two
    end
  end

  test "import:run gives an XML table's row_identifier: uuid as a UUIDv7, one per record, on every klass's rows" do
    with_import_files(SHARED_MAPPING.merge('row_identifier' => 'uuid'), SHARED_SOURCE, 'jsonl', source_filename: 's.xml') do |output_dir, source_name|
      run_import

      read = ->(name) { read_rows("#{output_dir}/#{source_name}.#{name}.mapped.jsonl", 'jsonl') }
      a, b = read.call('linkage').pluck('row_identifier')
      assert_match(/\A\h{8}-\h{4}-7\h{3}-[89ab]\h{3}-\h{12}\z/, a)
      refute_equal a, b
      assert_equal([a, a], read.call('treatment').pluck('row_identifier'))
    end
  end

  test 'an XML table refuses a shared_klass no column has' do
    error = assert_raises(ArgumentError) { NdrImportMapping.build_table(SHARED_MAPPING.merge('shared_klass' => 'Nope')) }
    assert_equal 'shared_klass Nope is not the klass of any column', error.message
  end

  test 'an XML table refuses a shared_klass with more than one numbered instance' do
    columns = [*SHARED_MAPPING['columns'], { 'column' => 'Other', 'klass' => 'Linkage#2', 'mappings' => [{ 'field' => 'other_id' }] }]
    error = assert_raises(ArgumentError) { NdrImportMapping.build_table(SHARED_MAPPING.merge('columns' => columns)) }
    assert_equal 'shared_klass Linkage must be one klass, not several numbered ones', error.message
  end

  test "import:run writes each repeat of a shared_klass's element with its own fields" do
    with_import_files(SHARED_MAPPING, SHARED_SOURCE.sub('<Id>A</Id>', '<Id>A</Id><Id>A2</Id>'), 'jsonl', source_filename: 's.xml') do |output_dir, source_name|
      run_import

      read = ->(name) { read_rows("#{output_dir}/#{source_name}.#{name}.jsonl", 'jsonl') }
      assert_equal [{ 'record_id' => 'A' }, { 'record_id' => 'A2' }, { 'record_id' => 'B' }], read.call('linkage.mapped')
      assert_equal [{ 'record_id' => 'A', 'start' => '1' }, { 'record_id' => 'A', 'start' => '2' }], read.call('treatment.mapped')
    end
  end

  METADATA_MAPPING = SHARED_MAPPING.merge(
    'metadata_klass' => 'Submission',
    'columns' => [
      { 'column' => 'Id', 'klass' => 'Submission', 'xml_cell' => { 'attribute' => 'root' }, 'mappings' => [{ 'field' => 'submission_id' }] },
      { 'column' => 'Count', 'klass' => 'Submission', 'mappings' => [{ 'field' => 'record_count' }] },
      *SHARED_MAPPING['columns']
    ]
  ).freeze

  test "import:run writes an XML table's metadata_klass once per file, from the root's elements that aren't records" do
    source = SHARED_SOURCE.sub('<x>', '<x><Id root="F1"/><Count>2</Count>')

    with_import_files(METADATA_MAPPING, source, 'jsonl', source_filename: 's.xml') do |output_dir, source_name|
      manifest = run_import

      read = ->(name) { read_rows("#{output_dir}/#{source_name}.#{name}.mapped.jsonl", 'jsonl') }
      assert_equal [{ 'submission_id' => 'F1', 'record_count' => '2' }], read.call('submission')
      assert_equal [{ 'record_id' => 'A' }, { 'record_id' => 'B' }], read.call('linkage')
      assert_equal 5, manifest['row_count']
      assert_equal 'SELECT "Id" AS "submission_id", "Count" AS "record_count" FROM belt_source.mapping.mapping',
                   Lineage::Sqlglot.queries(Import.new(ENV.fetch('MAPPING'), ENV.fetch('SOURCE'), output_dir, 'jsonl'))['Submission'].last
    end

    # A file with no records still says what it was
    with_import_files(METADATA_MAPPING, '<x><Id root="F2"/><Count>0</Count></x>', 'jsonl', source_filename: 's.xml') do |output_dir, source_name|
      run_import

      assert_equal [{ 'submission_id' => 'F2', 'record_count' => '0' }], read_rows("#{output_dir}/#{source_name}.submission.mapped.jsonl", 'jsonl')
    end
  end

  { 'Nope' => 'metadata_klass Nope is not the klass of any column',
    'Linkage' => 'shared_klass and metadata_klass must differ' }.each do |klass, message|
    test "an XML table refuses metadata_klass #{klass}" do
      error = assert_raises(ArgumentError) { NdrImportMapping.build_table(METADATA_MAPPING.merge('metadata_klass' => klass)) }
      assert_equal message, error.message
    end
  end

  ['//r', '/r', '*/r', 'child::r', 'r[@type="full"]', 'r | s', 'r/a | s/a', ''].each do |xpath|
    test "an XML table with a metadata_klass refuses xml_record_xpath #{xpath.inspect}, which names no one element" do
      error = assert_raises(ArgumentError) { NdrImportMapping.build_table(METADATA_MAPPING.merge('xml_record_xpath' => xpath)) }
      assert_match 'xml_record_xpath must start with the name of the element', error.message
      NdrImportMapping.build_table(SHARED_MAPPING.merge('xml_record_xpath' => xpath)) # fine without one
    end
  end

  test 'an XML table with a metadata_klass takes a path to its records' do
    ['r', 'Rs/r', 'Rs/*', 'Rs/r[@a="1|2"]', 'Rs//r'].each do |xpath|
      table = NdrImportMapping.build_table(METADATA_MAPPING.merge('xml_record_xpath' => xpath))
      root = Nokogiri::XML("<x><Count>1</Count><#{xpath[/\w+/]}/></x>").root
      assert_equal %w[Count], table.metadata_from(root).element_children.map(&:name)
    end
  end

  test 'import:run reads an XML source, one record per xml_record_xpath element' do
    mapping = {
      'klass' => 'Patient', 'xml_record_xpath' => 'record',
      'columns' => [
        { 'column' => 'name', 'mappings' => [{ 'field' => 'name' }] },
        { 'column' => 'sex', 'xml_cell' => { 'relative_path' => 'demographics', 'attribute' => 'code' },
          'mappings' => [{ 'field' => 'sex', 'map' => { 'M' => '1', 'F' => '2' } }] }
      ]
    }
    source = '<?xml version="1.0"?><root>' \
             '<record><name>Ann</name><demographics><sex code="F"/></demographics></record>' \
             '<record><name>Bob</name><demographics><sex code="M"/></demographics></record></root>'

    with_import_files(mapping, source, source_filename: 'source_data.xml') do |output_dir, source_name|
      ENV['DELIMITER'] = '|' # ignored: an XML table has no delimiter
      manifest = run_import

      assert_equal [{ 'name' => 'Ann', 'sex' => '2' }, { 'name' => 'Bob', 'sex' => '1' }],
                   read_rows("#{output_dir}/#{source_name}.patient.mapped.csv", 'csv')
      assert_equal [{ 'name' => 'Ann', 'sex' => 'F' }, { 'name' => 'Bob', 'sex' => 'M' }],
                   read_rows("#{output_dir}/#{source_name}.patient.raw.csv", 'csv')
      assert_equal 2, manifest['row_count']
    end
  end

  test "import:run maps the virtual :xmlns column, the root element's namespace, onto an XML table's rows" do
    version = { 'field' => 'version', 'replace' => [{ /\A.*Msg-v/ => '' }, { '-' => '.' }] }
    mapping = {
      'xml_record_xpath' => '\Ar\z', 'pattern_match_record_xpath' => true, 'metadata_klass' => 'Submission',
      'columns' => [
        { 'column' => 'Count', 'klass' => 'Submission', 'mappings' => [{ 'field' => 'count' }] },
        { 'column' => :xmlns, 'klass' => 'Submission', 'mappings' => [version] },
        { 'column' => 'Id', 'klass' => 'Record', 'mappings' => [{ 'field' => 'id' }] },
        { 'column' => :xmlns, 'klass' => 'Record', 'mappings' => [version] }
      ]
    }
    # Prefixed, as COSD's is: the records themselves are in no namespace
    source = '<m:x xmlns:m="urn:example:Msg-v9-0-1"><Count>1</Count><r><Id>A</Id></r></m:x>'

    with_import_files(mapping, source, 'jsonl', source_filename: 's.xml') do |output_dir, source_name|
      run_import

      read = ->(name) { read_rows("#{output_dir}/#{source_name}.#{name}.mapped.jsonl", 'jsonl') }
      assert_equal [{ 'count' => '1', 'version' => '9.0.1' }], read.call('submission')
      assert_equal [{ 'id' => 'A', 'version' => '9.0.1' }], read.call('record')
    end

    with_import_files(mapping, '<x><Count>0</Count></x>', 'jsonl', source_filename: 's.xml') do |output_dir, source_name|
      run_import

      assert_equal [{ 'count' => '0', 'version' => nil }], read_rows("#{output_dir}/#{source_name}.submission.mapped.jsonl", 'jsonl')
    end
  end

  test "import:run maps the virtual :filename column onto an XML table's rows, its metadata_klass's included" do
    mapping = {
      'xml_record_xpath' => 'r', 'metadata_klass' => 'Submission',
      'columns' => [
        { 'column' => 'Count', 'klass' => 'Submission', 'mappings' => [{ 'field' => 'count' }] },
        { 'column' => :filename, 'klass' => 'Submission', 'mappings' => [{ 'field' => 'source_blob' }] },
        { 'column' => 'Id', 'klass' => 'Record', 'mappings' => [{ 'field' => 'id' }] },
        { 'column' => :filename, 'klass' => 'Record', 'mappings' => [{ 'field' => 'source_blob' }] }
      ]
    }

    with_import_files(mapping, '<x><Count>2</Count><r><Id>A</Id></r><r><Id>B</Id></r></x>', 'jsonl', source_filename: 's.xml') do |output_dir, source_name|
      run_import

      read = ->(name) { read_rows("#{output_dir}/#{source_name}.#{name}.mapped.jsonl", 'jsonl') }
      assert_equal [{ 'count' => '2', 'source_blob' => 's.xml' }], read.call('submission')
      assert_equal [{ 'id' => 'A', 'source_blob' => 's.xml' }, { 'id' => 'B', 'source_blob' => 's.xml' }], read.call('record')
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

    with_import_files(mapping, "Sex\nF\nM\n") do |output_dir, source_name|
      run_import

      expected_filename = File.basename(ENV.fetch('SOURCE'))
      assert_equal "source_blob,sex\n#{expected_filename},F\n#{expected_filename},M\n",
                   File.read("#{output_dir}/#{source_name}.patient.mapped.csv")
    end
  end

  test 'import:run writes one klass\'s files when every column shares one column-level klass' do
    mapping = {
      'header_lines' => 1,
      'columns' => [
        { 'column' => 'NHS', 'klass' => 'Patient', 'mappings' => [{ 'field' => 'nhsnumber' }] },
        { 'column' => 'Name', 'klass' => ['Patient'], 'mappings' => [{ 'field' => 'name' }] }
      ]
    }

    with_import_files(mapping, "NHS,Name\n123,Ann\n") do |output_dir, source_name|
      run_import

      assert_equal "nhsnumber,name\n123,Ann\n", File.read("#{output_dir}/#{source_name}.patient.mapped.csv")
      assert_equal %w[patient.mapped.csv patient.raw.csv], output_files(output_dir, source_name)
    end
  end

  test 'import:run reports row_count and files to Dagster Pipes when launched under it' do
    with_import_files(MULTI_KLASS_MAPPING, "NHS,Name,Test1,Test2\n123,Ann,5,7\n") do
      with_pipes_messages do |messages_file|
        manifest = run_import

        methods = File.readlines(messages_file.path).map { |line| JSON.parse(line)['method'] }
        assert_equal %w[opened report_asset_materialization closed], methods

        metadata = JSON.parse(File.readlines(messages_file.path)[1])['params']['metadata'].transform_values { _1['raw_value'] }
        assert_equal({ 'row_count' => 3, 'row_count.Patient' => 1, 'row_count.Test' => 2, 'files' => manifest['files'] },
                     metadata)
      end
    end
  end

  private

  # Points MAPPING/SOURCE/OUTPUT_DIR/FORMAT at a temp mapping, source and output directory for one
  # run, yielding the output directory and the source's basename without its extension.
  def with_import_files(mapping, source, format = 'csv', source_filename: 'source_data.csv')
    Dir.mktmpdir do |dir|
      ENV['MAPPING'] = File.join(dir, 'mapping.yml').tap { |path| File.write(path, YAML.dump(mapping)) }
      ENV['SOURCE'] = File.join(dir, source_filename).tap { |path| File.binwrite(path, source) }
      ENV['OUTPUT_DIR'] = File.join(dir, 'out').tap { |path| Dir.mkdir(path) }
      ENV['FORMAT'] = format

      yield ENV.fetch('OUTPUT_DIR'), File.basename(source_filename, '.*')
    end
  end

  # Runs the task, returning the JSON manifest it printed to stdout.
  def run_import
    JSON.parse(capture_io { Rake::Task['import:run'].execute }.first)
  end

  def output_files(output_dir, source_name)
    Dir.children(output_dir).select { |name| File.file?(File.join(output_dir, name)) }.
      map { |name| name.delete_prefix("#{source_name}.") }.sort
  end

  def read_rows(path, format)
    case format
    when 'csv' then CSV.read(path, headers: true).map(&:to_h)
    when 'jsonl' then File.readlines(path).map { |line| JSON.parse(line) }
    when 'parquet' then Parquet.each_row(path).to_a
    end
  end

  # Launches the task as if under Dagster Pipes, with one asset in scope, yielding the messages file.
  def with_pipes_messages
    Tempfile.create(['messages', '.jsonl']) do |messages_file|
      ENV['DAGSTER_PIPES_CONTEXT'] = encode_pipes_param({ 'data' => { 'asset_keys' => ['landing/patients'] } })
      ENV['DAGSTER_PIPES_MESSAGES'] = encode_pipes_param({ 'path' => messages_file.path })
      yield messages_file
    end
  end

  def encode_pipes_param(value)
    Base64.strict_encode64(Zlib::Deflate.deflate(value.to_json))
  end
end
