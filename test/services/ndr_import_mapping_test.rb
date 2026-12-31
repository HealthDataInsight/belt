require 'test_helper'

class NdrImportMappingTest < ActiveSupport::TestCase
  test 'build translates tabular form-shape fields into the real ndr_import shape' do
    form_hash = {
      'mapping_type' => 'tabular',
      'klass' => 'Patient',
      'header_lines' => '1',
      'columns' => [
        {
          'column' => 'Sex', 'decode_base64' => '1',
          'mappings' => [
            {
              'field' => 'sex', 'clean' => 'sex',
              'replace' => {
                '0' => { 'from' => 'M', 'match' => 'exact', 'to' => 'Male' },
                '1' => { 'from' => 'F.', 'match' => 'exact_ignore_case', 'to' => 'Female' },
                '2' => { 'from' => '\AU', 'match' => 'regexp', 'to' => 'Unknown' },
                '3' => { 'from' => '(', 'match' => 'regexp', 'to' => 'dropped: does not compile' }
              }
            }
          ]
        }
      ]
    }

    built = NdrImportMapping.build(form_hash)

    assert_equal 'Patient', built['klass']
    assert_equal 1, built['header_lines']
    column = built['columns'].first
    assert_equal [:base64], column['decode']
    field = column['mappings'].first
    assert_equal :sex, field['clean']
    assert_equal [{ /\AM\z/ => 'Male' }, { /\AF\.\z/i => 'Female' }, { /\AU/ => 'Unknown' }], field['replace']
  end

  test 'to_form_hash is the inverse of build for every form-supported field' do
    ndr_hash = {
      'klass' => 'Patient',
      'header_lines' => 1,
      'columns' => [
        {
          'column' => 'Sex', 'decode' => [:base64],
          'mappings' => [
            { 'field' => 'sex', 'clean' => :sex, 'replace' => [{ /\ADR A \(Smith\)\z/i => 'C1234567' }] }
          ]
        }
      ]
    }

    form_hash = NdrImportMapping.to_form_hash(ndr_hash)

    assert_equal 'tabular', form_hash['mapping_type']
    column = form_hash['columns'].first
    assert column['decode_base64']
    refute column['decode_word_doc']
    field = column['mappings'].first
    assert_equal 'sex', field['clean']
    assert_equal [{ 'from' => 'DR A (Smith)', 'to' => 'C1234567', 'match' => 'exact_ignore_case' }], field['replace']
  end

  test "to_form_hash accepts decode/clean written as plain strings, without Ruby's symbol colon" do
    ndr_hash = {
      'columns' => [
        { 'column' => 'Blob', 'decode' => ['base64'], 'mappings' => [{ 'field' => 'text', 'clean' => 'upcase' }] }
      ]
    }

    form_hash = NdrImportMapping.to_form_hash(ndr_hash)

    assert form_hash['columns'].first['decode_base64']
    assert_equal 'upcase', form_hash['columns'].first['mappings'].first['clean']
  end

  test "build falls back to a column's standard_mapping name when it has no column of its own" do
    form_hash = NdrImportMapping.to_form_hash('columns' => [{ 'standard_mapping' => 'surname' }])

    assert_equal 'surname', form_hash['columns'].first['column']
  end

  test "build carries a fixed-width column's unpack_pattern through" do
    form_hash = {
      'mapping_type' => 'fixed_width',
      'klass' => 'Patient',
      'columns' => [
        { 'column' => 'code', 'unpack_pattern' => 'a5', 'mappings' => [{ 'field' => 'code' }] }
      ]
    }

    built = NdrImportMapping.build(form_hash)

    assert_equal 'a5', built['columns'].first['unpack_pattern']
  end

  test "to_form_hash infers fixed_width from a column's unpack_pattern" do
    ndr_hash = {
      'klass' => 'Patient',
      'columns' => [
        { 'column' => 'code', 'unpack_pattern' => 'a5', 'mappings' => [{ 'field' => 'code' }] }
      ]
    }

    form_hash = NdrImportMapping.to_form_hash(ndr_hash)

    assert_equal 'fixed_width', form_hash['mapping_type']
    assert_equal 'a5', form_hash['columns'].first['unpack_pattern']
  end

  test 'build compiles non-tabular line patterns and captures into real Regexp objects' do
    form_hash = {
      'mapping_type' => 'non_tabular',
      'start_line_pattern' => '^------$',
      'end_in_a_record' => '1',
      'columns' => [
        {
          'column' => 'id', 'non_tabular_lines_from' => '0', 'non_tabular_capture' => '^(\\d+)',
          'mappings' => [{ 'field' => 'id' }]
        }
      ]
    }

    built = NdrImportMapping.build(form_hash)

    assert_instance_of Regexp, built['start_line_pattern']
    assert_equal '^------$', built['start_line_pattern'].source
    assert built['end_in_a_record']
    cell = built['columns'].first['non_tabular_cell']
    assert_equal 0, cell['lines']
    assert_instance_of Regexp, cell['capture']
  end

  test 'build treats a from/to line range as a Range, and a single line as an Integer' do
    single = NdrImportMapping.build_lines('2', '2')
    range = NdrImportMapping.build_lines('2', '4')

    assert_equal 2, single
    assert_equal(2..4, range)
  end

  test 'build omits a malformed regex instead of raising' do
    form_hash = { 'mapping_type' => 'non_tabular', 'start_line_pattern' => '(unterminated', 'columns' => [] }

    built = NdrImportMapping.build(form_hash)

    assert_nil built['start_line_pattern']
  end

  test "to_form_hash infers non_tabular from start_line_pattern's presence and round-trips lines/capture" do
    ndr_hash = {
      'start_line_pattern' => /^---$/,
      'columns' => [
        { 'column' => 'addr', 'non_tabular_cell' => { 'lines' => 1..3, 'capture' => /(.*)/ }, 'mappings' => [] }
      ]
    }

    form_hash = NdrImportMapping.to_form_hash(ndr_hash)

    assert_equal 'non_tabular', form_hash['mapping_type']
    column = form_hash['columns'].first
    assert_equal 1, column['non_tabular_lines_from']
    assert_equal 3, column['non_tabular_lines_to']
    assert_equal '(.*)', column['non_tabular_capture']
  end

  test 'build preserves baseline fields the form has no field for, when unedited' do
    baseline = {
      'klass' => 'PathologyRecord',
      'canonical_name' => 'pathology',
      'filename_pattern' => /.*/i,
      'columns' => [
        { 'column' => 'a', 'mappings' => [{ 'field' => 'a', 'replace' => { /x/ => 'y' } }] }
      ]
    }
    form_hash = NdrImportMapping.to_form_hash(baseline)
    form_hash['mapping_type'] = 'tabular'

    built = NdrImportMapping.build(form_hash, baseline: baseline)

    assert_equal 'pathology', built['canonical_name']
    assert_equal(/.*/i, built['filename_pattern'])
    assert_equal({ /x/ => 'y' }, built['columns'].first['mappings'].first['replace'])
  end

  test 'build keeps an unchanged replace as written, drops it when every row is removed, and keeps map' do
    field_mapping = { 'field' => 'a', 'map' => { 'M' => 'Male' }, 'replace' => { /\AADD\z/ => 'RGT01', /\ANAN\z/ => 'RGM01' } }
    baseline = { 'columns' => [{ 'column' => 'a', 'mappings' => [field_mapping] }] }
    form_hash = NdrImportMapping.to_form_hash(baseline).merge('mapping_type' => 'tabular')

    assert_equal field_mapping, NdrImportMapping.build(form_hash, baseline: baseline)['columns'].first['mappings'].first

    form_hash['columns'].first['mappings'].first.delete('replace')
    built = NdrImportMapping.build(form_hash, baseline: baseline)['columns'].first['mappings'].first

    assert_equal({ 'field' => 'a', 'map' => { 'M' => 'Male' } }, built)
  end

  test 'to_form_hash shows any other regexp as a regular expression, its flags inline' do
    replace = [{ /\AM\z/ => 'a' }, { /M/ => 'b' }, { /\AM.\z/i => 'c' }]
    form_hash = NdrImportMapping.to_form_hash('columns' => [{ 'column' => 'a', 'mappings' => [{ 'field' => 'a', 'replace' => replace }] }])

    assert_equal [
      { 'from' => 'M', 'to' => 'a', 'match' => 'exact' },
      { 'from' => 'M', 'to' => 'b', 'match' => 'regexp' },
      { 'from' => '/\AM.\z/i', 'to' => 'c', 'match' => 'regexp' }
    ], form_hash['columns'].first['mappings'].first['replace']
    assert NdrImportMapping.replace_pattern('/\AM.\z/i', 'regexp').match?('mx')
    assert NdrImportMapping.replace_pattern('(?i-mx:\AM.\z)', 'regexp').match?('mx')
  end

  test 'replace_pattern reads a /literal/flags regular expression, nil for an unknown flag' do
    assert_equal(/\A.*\z/i, NdrImportMapping.replace_pattern('/\A.*\z/i', 'regexp'))
    assert NdrImportMapping.replace_pattern('/a\/b/', 'regexp').match?('a/b')
    assert_nil NdrImportMapping.replace_pattern('/\Amickey\z/oooof', 'regexp')
  end

  test 'to_form_hash leaves replace YAML-only (nil) unless it is regexp keys to string replacements' do
    [{ 'M' => 'Male' }, 'M -> Male', [{ /\AM\z/ => 1 }]].each do |replace|
      form_hash = NdrImportMapping.to_form_hash('columns' => [{ 'column' => 'a', 'mappings' => [{ 'field' => 'a', 'replace' => replace }] }])

      assert_nil form_hash['columns'].first['mappings'].first['replace'], replace.inspect
    end
  end

  test "build preserves a column's dynamic RegexpRange lines and capture flags when unedited" do
    cell = { 'lines' => RegexpRange.new(/\AHRE\z/, /\AHSN\z/, true), 'capture' => /\A(?:HRE)?(.*)\z/i, 'join' => "\n" }
    baseline_column = { 'column' => 'fulltextreport', 'non_tabular_cell' => cell, 'mappings' => [{ 'field' => 'fulltextreport' }] }
    baseline = { 'start_line_pattern' => /---/, 'columns' => [baseline_column] }
    form_hash = NdrImportMapping.to_form_hash(baseline)

    built = NdrImportMapping.build(form_hash, baseline: baseline)

    assert_equal cell, built['columns'].first['non_tabular_cell']
  end

  test 'build overrides a baseline regex when the submitted text actually differs' do
    baseline = { 'start_line_pattern' => /\Aold\z/i, 'columns' => [] }
    form_hash = { 'mapping_type' => 'non_tabular', 'start_line_pattern' => '\\Anew\\z' }

    built = NdrImportMapping.build(form_hash, baseline: baseline)

    assert_equal(/\Anew\z/, built['start_line_pattern'])
  end

  test 'build clears a baseline boolean when its checkbox is unchecked' do
    baseline_column = { 'column' => 'Secret', 'do_not_capture' => true, 'mappings' => [] }
    baseline = { 'columns' => [baseline_column] }
    form_hash = NdrImportMapping.to_form_hash(baseline)
    form_hash['columns'].first['do_not_capture'] = false

    built = NdrImportMapping.build(form_hash, baseline: baseline)

    refute built['columns'].first.key?('do_not_capture')
  end

  test "build matches submitted columns to baseline by param key, not position, so removing a middle column doesn't misattribute the rest" do
    baseline = {
      'columns' => [
        { 'column' => 'A', 'mappings' => [{ 'field' => 'a', 'replace' => 'A-marker' }] },
        { 'column' => 'B', 'mappings' => [{ 'field' => 'b', 'replace' => 'B-marker' }] },
        { 'column' => 'C', 'mappings' => [{ 'field' => 'c', 'replace' => 'C-marker' }] }
      ]
    }
    # Column "1" (B) removed client-side -- the remaining columns keep their original keys.
    form_hash = {
      'columns' => {
        '0' => { 'column' => 'A', 'mappings' => { '0' => { 'field' => 'a' } } },
        '2' => { 'column' => 'C', 'mappings' => { '0' => { 'field' => 'c' } } }
      }
    }

    built = NdrImportMapping.build(form_hash, baseline: baseline)

    assert_equal 2, built['columns'].size
    assert_equal 'A-marker', built['columns'][0]['mappings'].first['replace']
    assert_equal 'C-marker', built['columns'][1]['mappings'].first['replace']
  end

  %w[tabular xml non_tabular].each do |type|
    test "build drops unpack_pattern when a fixed-width mapping switches to #{type}" do
      cell = { 'lines' => 0, 'capture' => /(.*)/ }
      baseline = { 'start_line_pattern' => /-/,
                   'columns' => [{ 'column' => 'A', 'unpack_pattern' => 'a5', 'non_tabular_cell' => cell, 'mappings' => [{ 'field' => 'a' }] }] }
      column = { 'column' => 'A', 'unpack_pattern' => 'a5', 'non_tabular_lines_from' => '0', 'non_tabular_lines_to' => '0',
                 'non_tabular_capture' => '(.*)', 'mappings' => [{ 'field' => 'a' }] }

      built = NdrImportMapping.build({ 'mapping_type' => type, 'start_line_pattern' => '-', 'columns' => [column] }, baseline: baseline)

      assert_equal ['A'], built['columns'].pluck('column')
      refute NdrImportMapping.fixed_width?(built)
    end
  end

  test 'build drops stale fields from the other mapping type when mapping_type switches' do
    baseline = { 'start_line_pattern' => /---/, 'end_in_a_record' => true, 'columns' => [] }
    form_hash = { 'mapping_type' => 'tabular', 'klass' => 'Foo', 'header_lines' => '1' }

    built = NdrImportMapping.build(form_hash, baseline: baseline)

    refute built.key?('start_line_pattern')
    refute built.key?('end_in_a_record')
  end

  test 'build_table leaves klass unset when columns define their own, so ndr_import masks per klass' do
    table = NdrImportMapping.build_table('columns' => [{ 'column' => 'A', 'klass' => 'Foo', 'mappings' => [{ 'field' => 'a' }] }])

    assert_nil table.klass
    assert_equal 'Record', NdrImportMapping.build_table('columns' => [{ 'column' => 'A' }]).klass
  end

  test 'a column klass round-trips through the form as comma-separated text' do
    ndr_hash = { 'columns' => [{ 'column' => 'A', 'klass' => %w[Patient Test#1] }, { 'column' => 'B', 'klass' => 'Test#2' }] }

    form = NdrImportMapping.to_form_hash(ndr_hash)
    assert_equal(['Patient, Test#1', 'Test#2'], form['columns'].pluck('klass'))

    built = NdrImportMapping.build(form)
    assert_equal([%w[Patient Test#1], 'Test#2'], built['columns'].pluck('klass'))
  end

  test 'an XML mapping round-trips through the form, and switching type drops its XML options' do
    mapping = {
      'klass' => 'Patient', 'xml_record_xpath' => 'patient', 'format' => 'xml_table',
      'columns' => [{ 'column' => 'sex', 'xml_cell' => { 'relative_path' => 'demographics', 'attribute' => 'code' },
                      'mappings' => [{ 'field' => 'sex' }] }]
    }

    form = NdrImportMapping.to_form_hash(mapping)
    assert_equal %w[xml patient], form.values_at('mapping_type', 'xml_record_xpath')
    assert_equal %w[demographics code], form['columns'].first.values_at('xml_relative_path', 'xml_attribute')
    assert_equal mapping, NdrImportMapping.build(form.merge('header_lines' => '1'), baseline: mapping)
    assert_kind_of NdrImport::Xml::Table, NdrImportMapping.build_table(mapping)

    tabular = NdrImportMapping.build(form.merge('mapping_type' => 'tabular'), baseline: mapping)
    assert_equal %w[klass columns], tabular.keys
    assert_instance_of NdrImport::Table, NdrImportMapping.build_table(tabular)
  end

  test 'the XML table options, sections and virtual columns round-trip through the form with no baseline' do
    mapping = {
      'xml_record_xpath' => 'Book', 'row_identifier' => 'uuid', 'shared_klass' => 'Book', 'metadata_klass' => 'File',
      'columns' => [
        { 'column' => :filename, 'klass' => 'File', 'mappings' => [{ 'field' => 'filename' }] },
        { 'column' => :xmlns, 'klass' => 'File', 'mappings' => [{ 'field' => 'version' }] },
        { 'column' => 'Title', 'klass' => 'Book', 'mappings' => [{ 'field' => 'title' }] },
        { 'column' => 'Number', 'klass' => 'Chapter', 'xml_cell' => { 'relative_path' => 'Chapter', 'klass_section' => 'Chapter' },
          'mappings' => [{ 'field' => 'number' }] }
      ]
    }

    form = NdrImportMapping.to_form_hash(mapping)
    assert_equal %w[uuid Book File], form.values_at('row_identifier', 'shared_klass', 'metadata_klass')
    assert_equal [':filename', ':xmlns', 'Title', 'Number'], form['columns'].pluck('column')
    assert_equal 'Chapter', form['columns'].last['xml_klass_section']
    assert_equal mapping, NdrImportMapping.build(form)

    cleared = form.merge('row_identifier' => '', 'shared_klass' => '', 'metadata_klass' => '')
    cleared['columns'].last['xml_klass_section'] = ''
    built = NdrImportMapping.build(cleared, baseline: mapping)
    assert_equal %w[xml_record_xpath columns], built.keys
    assert_equal({ 'relative_path' => 'Chapter' }, built['columns'].last['xml_cell'])
  end

  test 'a tabular mapping keeps its row identifier and :filename column through the form' do
    mapping = { 'klass' => 'Patient', 'header_lines' => 1, 'row_identifier' => 'index',
                'columns' => [{ 'column' => :filename, 'mappings' => [{ 'field' => 'filename' }] }] }

    assert_equal mapping, NdrImportMapping.build(NdrImportMapping.to_form_hash(mapping))
  end

  test 'array: true round-trips through the form, and unticking it drops it' do
    mapping = YAML.safe_load_file(Rails.root.join('examples/05_xml_arrays.yml')).first

    form = NdrImportMapping.to_form_hash(mapping)
    assert_equal([nil, true, nil, true], form['columns'].map { _1['mappings'].first['array'] })
    assert_equal mapping, NdrImportMapping.build(form, baseline: mapping)

    form['columns'][1]['mappings'].first['array'] = '0'
    assert_nil NdrImportMapping.build(form, baseline: mapping)['columns'][1]['mappings'].first['array']
  end

  test 'array: { part: } round-trips through the form, and clearing the part leaves array: true' do
    mapping = YAML.safe_load_file(Rails.root.join('examples/06_xml_list_of_records.yml')).first

    form = NdrImportMapping.to_form_hash(mapping)
    assert_equal([nil, 'role', 'name', 'id', 'name'], form['columns'].map { _1['mappings'].first['array_part'] })
    assert_equal mapping, NdrImportMapping.build(form, baseline: mapping)

    form['columns'][2]['mappings'].first['array_part'] = ''
    assert_equal true, NdrImportMapping.build(form, baseline: mapping)['columns'][2]['mappings'].first['array']
  end

  { 'yes' => 'field author: array must be true or { part: <name> }, not "yes"',
    { 'part' => '' } => 'field author: array must be true or { part: <name> }, not {"part" => ""}',
    true => 'field author: give every column a part, or none',
    { 'part' => 'role' } => 'field author: part role is given twice' }.each do |array, message|
    test "an XML table refuses array: #{array.inspect} beside array: { part: role }" do
      mapping = YAML.safe_load_file(Rails.root.join('examples/06_xml_list_of_records.yml')).first
      mapping['columns'][2]['mappings'].first['array'] = array

      error = assert_raises(ArgumentError) { NdrImportMapping.build_table(mapping) }
      assert_equal message, error.message
    end
  end

  test 'an XML table refuses the parts of one field when they share no element to be read within' do
    mapping = YAML.safe_load_file(Rails.root.join('examples/06_xml_list_of_records.yml')).first
    mapping['columns'][2]['column'] = 'Editor'

    error = assert_raises(ArgumentError) { NdrImportMapping.build_table(mapping) }
    assert_equal 'field author: parts must be read within one element, not Author and Editor', error.message
  end
end
