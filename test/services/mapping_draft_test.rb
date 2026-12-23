require 'test_helper'

class MappingDraftTest < ActiveSupport::TestCase
  test 'proposes field mappings for recognisable columns and leaves the rest unmapped' do
    source = <<~CSV
      NHS Number,Surname,Sex,Postcode,Date of Birth,Admitted
      111 111 1111,Doe,F,CB22 3AD,04/07/1985,19850704
      987-654-3210,Smith,M,SW1A 1AA,23/12/1990,19901223
      2345678909,Fossil,,,17/11/1978,
    CSV

    draft = MappingDraft.call(source: source)

    assert_equal 1, draft['header_lines']
    assert_equal(['NHS Number', 'Surname', 'Sex', 'Postcode', 'Date of Birth', 'Admitted'], draft['columns'].pluck('column'))
    assert_equal 'nhsnumber', draft['columns'][0]['standard_mapping']
    assert_equal({ 'column' => 'Surname' }, draft['columns'][1])
    assert_equal 'sex', draft['columns'][2]['standard_mapping']
    assert_equal 'postcode', draft['columns'][3]['standard_mapping']
    assert_equal [{ 'field' => 'date_of_birth', 'format' => 'dd/mm/yyyy' }], draft['columns'][4]['mappings']
    assert_equal [{ 'field' => 'admitted', 'format' => 'yyyymmdd' }], draft['columns'][5]['mappings']
  end

  test 'a column below the confidence threshold is left unmapped' do
    rows = ((['1111111111'] * 49) + ['1234567890']).join("\n") # exactly 98% valid (one bad check digit in fifty) -- needs to be over
    draft = MappingDraft.call(source: "NHS Number,Other\n#{rows.gsub(/$/, ',x')}\n")

    assert_equal({ 'column' => 'NHS Number' }, draft['columns'][0])
  end

  test 'a column of bare 1s and 2s is not assumed to be sex' do
    draft = MappingDraft.call(source: "Code,Flag\n1,2\n2,1\n1,1\n")

    assert_equal [{ 'column' => 'Code' }, { 'column' => 'Flag' }], draft['columns']
  end

  test "returns nil for something that isn't a table" do
    assert_nil MappingDraft.call(source: "just some prose\nwith no delimiters\n")
    assert_nil MappingDraft.call(source: '')
  end

  test 'drafts an XML mapping with a column for every leaf, the way ndr_import finds them' do
    source = '<root><r><nhs>9434765919</nhs><d><dob>01/02/1990</dob><sex code="F"/></d></r>' \
             '<r><nhs>9434765870</nhs><d><dob>03/04/1980</dob><sex code="M"/><note>x</note></d></r></root>'

    draft = MappingDraft.call(source: source)

    assert_equal 'r', draft['xml_record_xpath']
    assert_equal [
      { 'column' => 'nhs', 'standard_mapping' => 'nhsnumber' },
      { 'column' => 'dob', 'xml_cell' => { 'relative_path' => 'd' },
        'mappings' => [{ 'field' => 'd_dob', 'format' => 'dd/mm/yyyy' }] },
      { 'column' => 'sex', 'xml_cell' => { 'relative_path' => 'd', 'attribute' => 'code' }, 'standard_mapping' => 'sex' },
      { 'column' => 'note', 'xml_cell' => { 'relative_path' => 'd' }, 'mappings' => [{ 'field' => 'd_note' }] }
    ], draft['columns']
    assert_nil MappingPreview.call(source: source, mapping: draft).error
  end

  test 'drafts an element that repeats within a record as a list, but not one only its section repeats' do
    draft = MappingDraft.call(source: Rails.root.join('examples/05_xml_arrays.xml').read)

    arrays = draft['columns'].to_h { |column| [column['column'], column['mappings'].pluck('array')] }
    assert_equal({ 'Id' => [nil], 'PlannedCancerTreatmentType' => [true], 'Start' => [nil], 'Surgeon' => [true] }, arrays)
    assert_nil MappingPreview.call(source: Rails.root.join('examples/05_xml_arrays.xml').read, mapping: draft).error
  end

  # The first book's first author has only a name, so the column for the text comes first. A
  # category's children aren't repeats themselves, only their section is, so they're drafted as a
  # section's fields, as any other section's are.
  test 'drafts an element that repeats with more than one part as a list of records, a column per part' do
    source = Rails.root.join('examples/06_xml_list_of_records.xml').read
    draft = MappingDraft.call(source: source)

    assert_equal([['Title', nil, [{ 'field' => 'title' }]],
                  ['Author', nil, [{ 'field' => 'author', 'array' => { 'part' => 'text' } }]],
                  ['Author', { 'attribute' => 'role' }, [{ 'field' => 'author', 'array' => { 'part' => 'role' } }]],
                  ['Id', { 'relative_path' => 'Category' }, [{ 'field' => 'category_id' }]],
                  ['Name', { 'relative_path' => 'Category' }, [{ 'field' => 'category_name' }]]],
                 draft['columns'].map { [_1['column'], _1['xml_cell'], _1['mappings']] })
    assert_nil MappingPreview.call(source: source, mapping: draft).error
  end
end
