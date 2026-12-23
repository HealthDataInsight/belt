require 'test_helper'

module Lineage
  class OpenLineageTest < ActiveSupport::TestCase
    teardown { %w[OPENLINEAGE_URL OPENLINEAGE_ENDPOINT].each { |name| ENV.delete(name) } }

    test 'column lineage for a tabular mapping marks fields IDENTITY or TRANSFORMATION from their options' do
      outputs = event_for('01_basic_csv.yml')['outputs']
      output = outputs.first
      lineage = output.dig('facets', 'columnLineage', 'fields')

      assert_equal %w[/tmp/out/source.patient.mapped.csv /tmp/out/source.patient.raw.csv], outputs.pluck('name')
      assert_equal({ 'name' => 'file', 'uri' => 'file:///' }, output.dig('facets', 'dataSource').slice('name', 'uri'))
      assert_equal %w[Surname Forename], lineage.dig('full_name', 'inputFields').pluck('field')
      assert_equal [{ 'type' => 'DIRECT', 'subtype' => 'TRANSFORMATION', 'description' => 'clean: :nhsnumber' }],
                   lineage.dig('nhsnumber', 'inputFields', 0, 'transformations')
    end

    test 'a non-tabular source is one content pseudo field that every field is captured from' do
      event = event_for('03_non_tabular.yml')
      lineage = event['outputs'].first.dig('facets', 'columnLineage', 'fields')
      surname = lineage.dig('surname', 'inputFields').sole

      assert_equal ['content'], event['inputs'].sole.dig('facets', 'schema', 'fields').pluck('name')
      assert_equal ['content'], lineage.values.flat_map { |field| field['inputFields'] }.pluck('field').uniq
      # surname comes via standard_mapping, which cleans it; servicereportidentifier is only captured.
      assert_equal [{ 'type' => 'DIRECT', 'subtype' => 'TRANSFORMATION',
                      'description' => 'capture lines 0 with /\A.{15}([^\,]*)\,/, clean: :name' }],
                   surname['transformations']
      assert_equal 'IDENTITY', lineage.dig('servicereportidentifier', 'inputFields', 0, 'transformations', 0, 'subtype')
    end

    test 'a RegexpRange of lines is written like a Range, not with its run-to-run object id' do
      raw = event_for('03_non_tabular.yml')['outputs'].last.dig('facets', 'columnLineage', 'fields')

      assert_match %r{\Acapture lines /\\A\\bHRE\[A-Z\]\\b\\z/\.\.\./\\A\\bHSN\[A-Z\]\\b/ with },
                   raw.dig('fulltextreport', 'inputFields', 0, 'transformations', 0, 'description')
    end

    test '.run posts START then COMPLETE, or FAIL when the block raises' do
      events = capture_posts(4) do |url|
        ENV['OPENLINEAGE_URL'] = url
        OpenLineage.run(import_for) { :done }
        assert_raises(RuntimeError) { OpenLineage.run(import_for) { raise 'boom' } }
      end.map(&:last)

      assert_equal %w[START COMPLETE START FAIL], events.pluck('eventType')
      assert_equal 'RuntimeError', events.last.dig('run', 'facets', 'errorMessage', 'message')
      assert_not_includes events.last.to_json, 'boom'
    end

    test 'the raw file gets each source column unchanged, before mapping' do
      lineage = event_for('01_basic_csv.yml')['outputs'].last.dig('facets', 'columnLineage', 'fields')

      assert_equal ['nhs number', 'surname', 'forename', 'date of birth'], lineage.keys
      assert_equal [{ 'namespace' => 'file', 'name' => File.expand_path('source.csv'), 'field' => 'NHS Number',
                      'transformations' => [{ 'type' => 'DIRECT', 'subtype' => 'IDENTITY' }] }],
                   lineage.dig('nhs number', 'inputFields')
    end

    test 'once the import has run, only the files it actually wrote are reported' do
      Dir.mktmpdir do |dir|
        source = File.join(dir, 'empty.csv').tap { |path| File.write(path, "NHS Number,Surname,Forename,Date of Birth\n") }
        import = Import.new(Rails.root.join('examples/01_basic_csv.yml'), source, dir, 'csv')
        lineage = OpenLineage.new(import)

        assert_equal 2, lineage.event('START')['outputs'].size
        import.run # a header-only source has no records, so no files
        assert_empty lineage.event('COMPLETE')['outputs']
      end
    end

    test 'no value read from the source reaches an event, even where ndr_import rewrites the mapping with it' do
      Dir.mktmpdir do |dir|
        # header_lines set on a source with no header: the regexp column "matches" a record's value.
        source = File.join(dir, 'source.csv').tap { |path| File.write(path, "SECRET_VALUE\nOTHER_VALUE\n") }
        mapping = File.join(dir, 'mapping.yml').tap do |path|
          File.write(path, YAML.dump('klass' => 'Patient', 'header_lines' => 1,
                                     'columns' => [{ 'column' => /secret/i, 'rawtext_name' => 'raw',
                                                     'mappings' => [{ 'field' => 'sex' }] }]))
        end
        import = Import.new(mapping, source, dir, 'csv')
        lineage = OpenLineage.new(import)
        import.run

        assert_not_includes lineage.event('COMPLETE', RuntimeError.new('SECRET_VALUE')).to_json, 'VALUE'
      end
    end

    test 'posts to OPENLINEAGE_URL joined with OPENLINEAGE_ENDPOINT, as the official Python client does' do
      paths = %w[api/v1/lineage marquez/api/v1/lineage].flat_map do |endpoint|
        capture_posts(1) do |url|
          ENV['OPENLINEAGE_URL'] = url
          ENV['OPENLINEAGE_ENDPOINT'] = endpoint unless endpoint == 'api/v1/lineage'
          OpenLineage.new(import_for).emit('START')
        end.map(&:first)
      end

      assert_equal %w[/api/v1/lineage /marquez/api/v1/lineage], paths
    end

    test 'a map_columname_to field comes INDIRECTly from each column whose name it takes, in both files' do
      mapping = { 'header_lines' => 1, 'columns' => [
        { 'column' => 'NHS', 'klass' => %w[Test#1 Test#2], 'mappings' => [{ 'field' => 'nhsnumber' }] },
        { 'column' => 'HbA1c', 'klass' => 'Test#1', 'map_columname_to' => 'test_name', 'mappings' => [{ 'field' => 'result' }] },
        { 'column' => 'Creatinine', 'klass' => 'Test#2', 'map_columname_to' => 'test_name',
          'mappings' => [{ 'field' => 'result' }] }
      ] }
      mapped, raw = event_for_mapping(mapping)['outputs'].map { |output| output.dig('facets', 'columnLineage') }

      [mapped, raw].each do |lineage|
        inputs = lineage.dig('fields', 'test_name', 'inputFields')
        assert_equal %w[HbA1c Creatinine], inputs.pluck('field')
        assert_equal [{ 'type' => 'INDIRECT', 'description' => "map_columname_to: the column's name, not its value" }],
                     inputs.flat_map { |input| input['transformations'] }.uniq
        assert_valid_open_lineage lineage, lineage['_schemaURL']
      end
    end

    test "a standard_mapping column's own options are merged over it, as the importer merges them" do
      mapping = { 'klass' => 'Patient', 'header_lines' => 1,
                  'columns' => [{ 'standard_mapping' => 'surname', 'rawtext_name' => 'family_name' }] }
      raw = event_for_mapping(mapping)['outputs'].last.dig('facets', 'columnLineage', 'fields')

      assert_equal ['family_name'], raw.keys
      assert_equal 'surname', raw.dig('family_name', 'inputFields', 0, 'field')
    end

    test 'a mapping file of several tables gives the lineage of every table, into the files they share' do
      mapping = [
        { 'klass' => 'Patient', 'header_lines' => 1, 'filename_pattern' => /\Aa/,
          'columns' => [{ 'column' => 'NHS', 'mappings' => [{ 'field' => 'nhsnumber' }] }] },
        { 'klass' => 'Patient', 'header_lines' => 1, 'filename_pattern' => /\Ab/,
          'columns' => [{ 'column' => 'ID', 'mappings' => [{ 'field' => 'nhsnumber' }] }] }
      ]
      event = event_for_mapping(mapping)

      assert_equal %w[NHS ID], event['inputs'].first.dig('facets', 'schema', 'fields').pluck('name')
      mapped = event['outputs'].first.dig('facets', 'columnLineage', 'fields')
      assert_equal %w[NHS ID], mapped.dig('nhsnumber', 'inputFields').pluck('field')
    end

    test 'events and every facet validate against the published OpenLineage schemas' do
      events = %w[01_basic_csv.yml 03_non_tabular.yml].flat_map do |example|
        lineage = OpenLineage.new(import_for(example))
        [lineage.event('START'), lineage.event('COMPLETE'), lineage.event('FAIL', RuntimeError.new('boom'))]
      end

      events.each do |event|
        assert_valid_open_lineage event, event['schemaURL']
        facets = event['run']['facets'].values + (event['inputs'] + event['outputs']).flat_map { |d| d['facets'].values }
        facets.each { |facet| assert_valid_open_lineage facet, facet['_schemaURL'] }
      end
    end

    private

    # Validates against the schemas vendored in test/fixtures/files/openlineage (fetched from
    # https://openlineage.io/spec/), so the test never touches the network.
    def assert_valid_open_lineage(document, schema_url)
      require 'json_schemer'
      schemer = JSONSchemer.schema({ '$ref' => schema_url }, ref_resolver: lambda do |uri|
        path = file_fixture("openlineage/#{uri.to_s.delete_prefix("#{OpenLineage::SPEC}/")}")
        JSON.parse(path.read)
      end)

      assert_empty schemer.validate(document).pluck('error'), "#{schema_url} rejected it"
    end

    def import_for(example = '01_basic_csv.yml')
      Import.new(Rails.root.join('examples', example), 'source.csv', '/tmp/out', 'csv')
    end

    def event_for(example)
      OpenLineage.new(import_for(example)).event('START')
    end

    def event_for_mapping(mapping)
      Tempfile.create(['mapping', '.yml']) do |file|
        file.write(YAML.dump(mapping))
        file.flush
        OpenLineage.new(Import.new(file.path, 'source.csv', '/tmp/out', 'csv')).event('START')
      end
    end

    # A throwaway HTTP server that answers COUNT POSTs with 201, returning their [path, JSON body]s.
    def capture_posts(count)
      # 127.0.0.1 is used in testing only (DevSkim DS162092 ignored): a throwaway local server
      # receives the events.
      server = TCPServer.new('127.0.0.1', 0) # DevSkim: ignore DS162092
      bodies = Thread.new do
        Array.new(count) do
          socket = server.accept
          path = socket.gets.split[1]
          length = 0
          while (line = socket.gets) != "\r\n"
            length = line.split(':').last.to_i if line.downcase.start_with?('content-length')
          end
          body = socket.read(length)
          socket.write("HTTP/1.1 201 Created\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
          socket.close
          [path, JSON.parse(body)]
        end
      end
      yield "http://127.0.0.1:#{server.addr[1]}/" # DevSkim: ignore DS162092
      bodies.join(5)&.value || flunk("expected #{count} POSTs")
    ensure
      server&.close
    end
  end
end
