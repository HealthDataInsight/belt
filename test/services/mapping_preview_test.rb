require 'test_helper'

class MappingPreviewTest < ActiveSupport::TestCase
  MAPPING = {
    'klass' => 'Patient',
    'header_lines' => 1,
    'columns' => [
      { 'column' => 'NHS Number', 'mappings' => [{ 'field' => 'nhsnumber', 'clean' => :nhsnumber }] },
      { 'column' => 'Date of Birth', 'mappings' => [{ 'field' => 'date_of_birth', 'format' => 'dd/mm/yyyy' }] }
    ]
  }.freeze
  NON_TABULAR_ID_MAPPING = {
    'start_line_pattern' => /\A---\z/,
    'end_in_a_record' => true,
    'columns' => [
      { 'column' => 'id', 'non_tabular_cell' => { 'lines' => 0, 'capture' => /(\d+)/ }, 'mappings' => [{ 'field' => 'id' }] }
    ]
  }.freeze

  test 'transforms rows according to the mapping' do
    source = "NHS Number,Date of Birth\n123 456 7890,04/07/1985\n"

    result = MappingPreview.call(source: source, mapping: MAPPING)

    assert_nil result.error
    assert_equal %w[nhsnumber date_of_birth], result.columns
    assert_equal 1, result.rows.size
    assert_equal 'Patient', result.rows.first.klass
    assert_equal '1234567890', result.rows.first.fields['nhsnumber']
    assert_equal Date.new(1985, 7, 4), result.rows.first.fields['date_of_birth'].to_date
  end

  test 'rejects an out-of-range priority, order or zip_order instead of allocating a huge array' do
    %w[priority order zip_order].each do |option|
      mapping = { 'columns' => [{ 'column' => 'a', 'mappings' => [{ 'field' => 'x', option => 900_000_000 }] }] }

      result = MappingPreview.call(source: "a\nb\n", mapping: mapping)

      assert_equal "#{option} must be between 0 and 1000, not 900000000", result.error
    end
  end

  test 'refuses a source over the size limit instead of parsing it' do
    source = "a\n" * ((MappingPreview::MAX_SOURCE_BYTES / 2) + 1)

    result = MappingPreview.call(source: source, mapping: MAPPING)

    assert_equal 'Source is over 1 MB: preview a smaller sample', result.error
  end

  test 'a runaway user-written regex times out with an error instead of pinning the thread' do
    mapping = NON_TABULAR_ID_MAPPING.merge('start_line_pattern' => /^(\w+\s?)*\1$/)

    result = MappingPreview.call(source: "#{'a' * 30}!\n", mapping: mapping)

    assert_match(/timeout/i, result.error)
  end

  test 'applies a map replacement hash' do
    mapping = {
      'columns' => [
        { 'column' => 'Sex', 'mappings' => [{ 'field' => 'sex', 'map' => { 'M' => '1', 'F' => '2' } }] }
      ]
    }

    result = MappingPreview.call(source: "Sex\nF\n", mapping: mapping, delimiter: ',')

    assert_nil result.error
    assert_equal '2', result.rows.first.fields['sex']
  end

  test 'priority picks the lowest-priority present value when two columns map to the same field' do
    mapping = {
      'columns' => [
        { 'column' => 'ClinicianName', 'mappings' => [{ 'field' => 'consultantcode', 'priority' => 1 }] },
        { 'column' => 'ClinicianCode', 'mappings' => [{ 'field' => 'consultantcode', 'priority' => 0 }] }
      ]
    }

    result = MappingPreview.call(source: "ClinicianName,ClinicianCode\nDr Smith,C123\n", mapping: mapping, delimiter: ',')

    assert_nil result.error
    assert_equal 'C123', result.rows.first.fields['consultantcode']
  end

  test 'joins two columns into one field with a space separator, skipping blanks by default' do
    mapping = {
      'columns' => [
        { 'column' => 'Forename1', 'mappings' => [{ 'field' => 'forenames', 'order' => 1, 'join' => ' ' }] },
        { 'column' => 'Forename2', 'mappings' => [{ 'field' => 'forenames', 'order' => 2, 'join' => ' ' }] }
      ]
    }

    result = MappingPreview.call(source: "Forename1,Forename2\nJohn,James\nAnne,\n", mapping: mapping, delimiter: ',')

    assert_nil result.error
    assert_equal 'John James', result.rows[0].fields['forenames']
    assert_equal 'Anne', result.rows[1].fields['forenames'], 'blank middle name should be compacted out, not leave a trailing space'
  end

  test 'compact: false keeps a blank column instead of compacting it out when joining' do
    mapping = {
      'columns' => [
        { 'column' => 'Forename1', 'mappings' => [{ 'field' => 'forenames', 'order' => 1, 'join' => ' ', 'compact' => false }] },
        { 'column' => 'Forename2', 'mappings' => [{ 'field' => 'forenames', 'order' => 2, 'join' => ' ', 'compact' => false }] }
      ]
    }

    result = MappingPreview.call(source: "Forename1,Forename2\nAnne,\n", mapping: mapping, delimiter: ',')

    assert_nil result.error
    assert_equal 'Anne ', result.rows.first.fields['forenames']
  end

  test 'zips two split lists from different columns into one field' do
    mapping = {
      'columns' => [
        { 'column' => 'Codes', 'mappings' => [{ 'field' => 'drugs', 'zip_order' => 1, 'split_char' => ';' }] },
        { 'column' => 'Doses', 'mappings' => [{ 'field' => 'drugs', 'zip_order' => 2 }] }
      ]
    }

    result = MappingPreview.call(source: "Codes,Doses\nA10;B20,5mg;10mg\n", mapping: mapping, delimiter: ',')

    assert_nil result.error
    assert_equal [%w[A10 5mg], %w[B20 10mg]], result.rows.first.fields['drugs']
  end

  test 'decode base64 decodes the raw value before any field mapping sees it' do
    mapping = {
      'columns' => [
        { 'column' => 'Blob', 'decode' => [:base64], 'mappings' => [{ 'field' => 'text' }] }
      ]
    }
    encoded = Base64.encode64('Hello NHS')

    result = MappingPreview.call(source: "Blob\n#{encoded}", mapping: mapping, delimiter: ',')

    assert_nil result.error
    assert_equal 'Hello NHS', result.rows.first.fields['text']
  end

  test 'do_not_capture skips a column entirely, even if it has field mappings' do
    mapping = {
      'columns' => [
        { 'column' => 'Secret', 'do_not_capture' => true, 'mappings' => [{ 'field' => 'secret' }] },
        { 'column' => 'Name', 'mappings' => [{ 'field' => 'name' }] }
      ]
    }

    result = MappingPreview.call(source: "Secret,Name\nshh,Jane\n", mapping: mapping, delimiter: ',')

    assert_nil result.error
    assert_equal %w[name], result.columns
    assert_equal 'Jane', result.rows.first.fields['name']
  end

  test 'surfaces a header mismatch as an error instead of raising' do
    source = "WRONG,HEADER\n1,2\n"

    result = MappingPreview.call(source: source, mapping: MAPPING)

    assert_includes result.error, 'Header is not valid'
    assert_empty result.rows
  end

  test 'surfaces a missing columns list as an error' do
    result = MappingPreview.call(source: "a,b\n1,2\n", mapping: { 'klass' => 'Patient' })

    assert_includes result.error, 'column'
  end

  test 'transforms a fixed-width mapping by unpacking each raw line at its column widths' do
    mapping = {
      'klass' => 'Patient',
      'columns' => [
        { 'column' => 'code', 'unpack_pattern' => 'a5', 'mappings' => [{ 'field' => 'code' }] },
        { 'column' => 'name', 'unpack_pattern' => 'a10', 'mappings' => [{ 'field' => 'name' }] }
      ]
    }

    result = MappingPreview.call(source: "RGT01Mouse     \n", mapping: mapping)

    assert_nil result.error
    assert_equal 'RGT01', result.rows.first.fields['code']
    assert_equal 'Mouse', result.rows.first.fields['name']
  end

  test 'transforms a non-tabular mapping using raw lines instead of CSV rows' do
    result = MappingPreview.call(source: "---\n42\n", mapping: NON_TABULAR_ID_MAPPING)

    assert_nil result.error
    assert_equal '42', result.rows.first.fields['id']
  end

  test 'highlights the exact occurrence a greedy pattern matches, not the first lookalike' do
    mapping = {
      'start_line_pattern' => /\A---\z/,
      'end_in_a_record' => true,
      'columns' => [
        { 'column' => 'code', 'non_tabular_cell' => { 'lines' => 0, 'capture' => /.*code:(\w+)/ },
          'mappings' => [{ 'field' => 'code' }] }
      ]
    }
    line = ' code:AAA junk code:BBB '
    result = MappingPreview.call(source: "---\n#{line}\n", mapping: mapping)

    assert_nil result.error
    assert_equal 'BBB', result.rows.first.fields['code']
    highlight = result.highlights.sole
    assert_equal 'BBB', line[highlight.start...highlight.finish]
  end

  test 'record_line_numbers resets per record, matching non_tabular_cell.lines, but highlights still target absolute source lines' do
    source = "---\n1\n---\n2\n"

    result = MappingPreview.call(source: source, mapping: NON_TABULAR_ID_MAPPING)

    assert_nil result.error
    assert_equal(%w[1 2], result.rows.map { |row| row.fields['id'] })
    # Line 0 is the "---" separator, outside any record.
    assert_nil result.record_line_numbers[0]
    # Line 1 ("1") and line 3 ("2") are each the first line of their own record.
    assert_equal 0, result.record_line_numbers[1]
    assert_equal 0, result.record_line_numbers[3]
    assert_equal [1, 3], result.highlights.map(&:line_number).sort
  end

  test 'composes offsets across a chained (array) capture back to the original line' do
    mapping = {
      'start_line_pattern' => /\A---\z/,
      'end_in_a_record' => true,
      'columns' => [
        { 'column' => 'tag', 'non_tabular_cell' => { 'lines' => 0, 'capture' => [/tag=(\S+)/, /^.(.*).$/] },
          'mappings' => [{ 'field' => 'tag' }] }
      ]
    }
    line = 'tag=[xyz]'
    result = MappingPreview.call(source: "---\n#{line}\n", mapping: mapping)

    assert_nil result.error
    assert_equal 'xyz', result.rows.first.fields['tag']
    highlight = result.highlights.sole
    assert_equal 'xyz', line[highlight.start...highlight.finish]
  end

  test 'a mapping with column-level klasses yields one row per klass instance, grouped into one table per klass' do
    result = MappingPreview.call(source: "NHS,Name,Test1,Test2\n123,Ann,5,7\n", mapping: MULTI_KLASS_MAPPING)

    assert_nil result.error
    assert_equal %w[Patient Test], result.tables.keys
    assert_equal %w[nhsnumber name], result.tables['Patient'][:columns]
    assert_equal([['Test#1', { 'nhsnumber' => '123', 'result' => '5' }], ['Test#2', { 'nhsnumber' => '123', 'result' => '7' }]],
                 result.tables['Test'][:rows].map { |row| [row.klass, row.fields] })
  end

  test 'a column missing its klass in a multi-klass mapping explains how to fix it' do
    mapping = MULTI_KLASS_MAPPING.merge('columns' => MULTI_KLASS_MAPPING['columns'] + [{ 'column' => 'X' }])

    result = MappingPreview.call(source: "NHS,Name,Test1,Test2,X\n1,2,3,4,5\n", mapping: mapping)

    assert_match 'Missing klass for column(s): X', result.error
    assert_match 'record type', result.error
  end

  test 'a fixed-width mapping with column-level klasses unpacks every klass at the right offsets' do
    mapping = {
      'columns' => [
        { 'column' => 'id', 'klass' => %w[A B], 'unpack_pattern' => 'a3', 'mappings' => [{ 'field' => 'id' }] },
        { 'column' => 'a', 'klass' => 'A', 'unpack_pattern' => 'a1', 'mappings' => [{ 'field' => 'a' }] },
        { 'column' => 'b', 'klass' => 'B', 'unpack_pattern' => 'a2', 'mappings' => [{ 'field' => 'b' }] }
      ]
    }

    result = MappingPreview.call(source: "123X50\n", mapping: mapping)

    assert_nil result.error
    assert_equal [{ 'id' => '123', 'a' => 'X' }, { 'id' => '123', 'b' => '50' }], result.rows.map(&:fields)
  end

  test 'a multi-klass non-tabular mapping highlights every record, tagged with its row index and klasses' do
    mapping = NON_TABULAR_ID_MAPPING.merge(
      'columns' => [
        NON_TABULAR_ID_MAPPING['columns'].first.merge('klass' => %w[A B]),
        { 'column' => 'x', 'klass' => 'B', 'non_tabular_cell' => { 'lines' => 1, 'capture' => /(\w+)/ },
          'mappings' => [{ 'field' => 'x' }] }
      ]
    )

    result = MappingPreview.call(source: "---\n12\nfoo\n---\n34\nbar\n", mapping: mapping)

    assert_nil result.error
    assert_equal 4, result.rows.size
    assert_equal([[0, 'id', %w[A B]], [0, 'x', %w[B]], [1, 'id', %w[A B]], [1, 'x', %w[B]]],
                 result.highlights.map { |h| [h.row_index, h.column, h.klasses] })
  end

  test 'an XML mapping reads one row per record element, including nested elements and attributes' do
    mapping = NdrImportMapping.normalize(YAML.unsafe_load_file(Rails.root.join('examples/04_basic_xml.yml')))

    result = MappingPreview.call(source: Rails.root.join('examples/04_basic_xml.xml').read, mapping: mapping)

    assert_nil result.error
    assert_equal(['Jane Doe', 'John Smith'], result.rows.map { |row| row.fields['full_name'] })
    assert_equal(%w[2 1], result.rows.map { |row| row.fields['sex'] })
  end

  test 'an XML mapping says what is missing rather than failing obscurely' do
    mapping = { 'xml_record_xpath' => '', 'columns' => [{ 'column' => 'a', 'mappings' => [{ 'field' => 'a' }] }] }

    assert_match 'xml_record_xpath', MappingPreview.call(source: '<r><a>1</a></r>', mapping: mapping).error
    assert_equal 'Source is not XML',
                 MappingPreview.call(source: "a\n1\n", mapping: mapping.merge('xml_record_xpath' => 'a')).error
  end

  test 'an XML mapping highlights each value in the source, under the field it fills' do
    mapping = NdrImportMapping.normalize(YAML.unsafe_load_file(Rails.root.join('examples/04_basic_xml.yml')))
    source = Rails.root.join('examples/04_basic_xml.xml').read
    captured = ->(text) { MappingPreview.call(source: text, mapping: mapping).highlights.map { |h| [h.row_index, h.column, text.split("\n")[h.line_number][h.start...h.finish]] } }

    expected = [[0, 'nhsnumber', '9434765919'], [0, 'full_name', 'Doe'], [0, 'full_name', 'Jane'],
                [0, 'birth_date', '1985-07-04'], [0, 'sex', 'F']]
    assert_equal expected, captured.call(source).first(5)
    # One line, and a comment holding a tag the scan has to skip
    assert_equal expected, captured.call(source.gsub(/>\s+</, '><').sub('<patients>', '<patients><!-- <patient> -->')).first(5)
    # Markup the scan can't pair with the parse gets no highlights rather than wrong ones
    assert_empty captured.call(source.sub('<patients>', '<patients><![CDATA[x]]x>'))
  end

  test 'an XML mapping highlights each repeat of an element under the klass ndr_import gave it' do
    source = "<root>\n<r><id>1</id><t><v>a</v></t><t><v>b</v></t></r>\n</root>"
    mapping = {
      'xml_record_xpath' => 'r',
      'columns' => [
        { 'column' => 'id', 'klass' => 'P', 'mappings' => [{ 'field' => 'id' }] },
        { 'column' => 'v', 'klass' => 'T#1', 'xml_cell' => { 'relative_path' => 't' }, 'mappings' => [{ 'field' => 'v' }] }
      ]
    }

    result = MappingPreview.call(source: source, mapping: mapping)

    assert_equal %w[P T#1#1 T#1#2], result.rows.map(&:klass)
    assert_equal([['id', ['P'], '1'], ['v', ['T#1#1'], 'a'], ['v', ['T#1#2'], 'b']],
                 result.highlights.map { |h| [h.column, h.klasses, source.split("\n")[h.line_number][h.start...h.finish]] })
  end

  test 'an array: true field previews as one list per row, each item highlighted on its own' do
    mapping = YAML.safe_load_file(Rails.root.join('examples/05_xml_arrays.yml')).first
    source = Rails.root.join('examples/05_xml_arrays.xml').read

    result = MappingPreview.call(source: source, mapping: mapping)

    assert_nil result.error
    assert_equal([['CosdLinkage', nil], ['CosdRecord', %w[01 02 05]], ['CosdTreatment#1', %w[C111]],
                  ['CosdTreatment#2', %w[C222 C333 C444]],
                  ['CosdLinkage', nil], ['CosdRecord', %w[06]], ['CosdTreatment', %w[C555 C666]]],
                 result.rows.map { |row| [row.klass, row.fields['planned'] || row.fields['surgeon']] })
    assert_equal({ 'CosdLinkage' => 2, 'CosdRecord' => 2, 'CosdTreatment' => 3 }, result.tables.transform_values { _1[:rows].size })
    surgeons = result.highlights.select { _1.column == 'surgeon' }
    assert_equal([[['CosdTreatment#1'], 'C111'], [['CosdTreatment#2'], 'C222'], [['CosdTreatment#2'], 'C333']],
                 surgeons.first(3).map { |h| [h.klasses, source.split("\n")[h.line_number][h.start...h.finish]] })
  end
  test 'an XML :xmlns column previews as the root element\'s namespace' do
    mapping = { 'xml_record_xpath' => 'r', 'klass' => 'Record',
                'columns' => [{ 'column' => 'Id', 'mappings' => [{ 'field' => 'id' }] },
                              { 'column' => :xmlns, 'mappings' => [{ 'field' => 'namespace' }] }] }

    result = MappingPreview.call(source: "<m:x xmlns:m=\"urn:a\">\n<r><Id>A</Id></r>\n</m:x>", mapping: mapping)

    assert_nil result.error
    assert_equal [{ 'id' => 'A', 'namespace' => 'urn:a' }], result.rows.map(&:fields)
  end

  test "an XML metadata_klass previews as one row before the records, from the root's non-record elements" do
    mapping = { 'xml_record_xpath' => 'r', 'metadata_klass' => 'Submission',
                'columns' => [{ 'column' => 'Count', 'klass' => 'Submission', 'mappings' => [{ 'field' => 'count' }] },
                              { 'column' => 'Id', 'klass' => 'Record', 'mappings' => [{ 'field' => 'id' }] }] }

    result = MappingPreview.call(source: "<x>\n<Count>2</Count>\n<r><Id>A</Id></r>\n<r><Id>B</Id></r>\n</x>", mapping: mapping)

    assert_nil result.error
    assert_equal([['Submission', { 'count' => '2' }], ['Record', { 'id' => 'A' }], ['Record', { 'id' => 'B' }]],
                 result.rows.map { [_1.klass, _1.fields] })
  end

  test 'a tab-separated source is split on its tabs' do
    mapping = { 'columns' => %w[A B].map { { 'column' => _1, 'mappings' => [{ 'field' => _1.downcase }] } } }

    result = MappingPreview.call(source: "A\tB\n1,5\t2\n", mapping: mapping, delimiter: "\t")

    assert_nil result.error
    assert_equal [{ 'a' => '1,5', 'b' => '2' }], result.rows.map(&:fields)
  end
end
