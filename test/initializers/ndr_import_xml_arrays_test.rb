require 'test_helper'

# config/initializers/ndr_import_xml_arrays.rb, run through ndr_import's real NdrImport::Xml::Table.
# Uses nothing but ndr_import and Nokogiri, so these can move to ndr_import with the patch.
#
# REC-1 repeats PlannedCancerTreatmentType directly in the record, and has two Treatment sections,
# with one surgeon and then three (one blank); REC-2 has one PlannedCancerTreatmentType and one
# Treatment with two surgeons.
class NdrImportXmlArraysTest < ActiveSupport::TestCase
  XML = <<~XML.freeze
    <Records>
      <Record><Id>REC-1</Id>
        <CancerCarePlan>
          <PlannedCancerTreatmentType code="01"/>
          <PlannedCancerTreatmentType code="02"/>
          <PlannedCancerTreatmentType code="05"/>
        </CancerCarePlan>
        <Treatment><Start>2024-02-01</Start><Surgeon code="C111"/></Treatment>
        <Treatment><Start>2024-03-01</Start><Surgeon code="C222"/><Surgeon code=""/><Surgeon code="C444"/></Treatment>
      </Record>
      <Record><Id>REC-2</Id>
        <CancerCarePlan><PlannedCancerTreatmentType code="06"/></CancerCarePlan>
        <Treatment><Start>2024-04-01</Start><Surgeon code="C555"/><Surgeon code="C666"/></Treatment>
      </Record>
    </Records>
  XML

  ID = { 'column' => 'Id', 'klass' => 'CosdRecord', 'mappings' => [{ 'field' => 'id' }] }.freeze
  START = { 'column' => 'Start', 'klass' => 'CosdTreatment', 'xml_cell' => { 'relative_path' => 'Treatment' },
            'mappings' => [{ 'field' => 'start' }] }.freeze

  # A list directly in the record.
  def planned(xml_cell: {}, array: true)
    { 'column' => 'PlannedCancerTreatmentType', 'klass' => 'CosdRecord',
      'xml_cell' => { 'relative_path' => 'CancerCarePlan', 'attribute' => 'code' }.merge(xml_cell),
      'mappings' => [{ 'field' => 'planned', 'array' => array }.compact_blank] }
  end

  # A list in a repeated section.
  def surgeon(xml_cell: {}, array: true)
    { 'column' => 'Surgeon', 'klass' => 'CosdTreatment',
      'xml_cell' => { 'relative_path' => 'Treatment', 'attribute' => 'code', 'klass_section' => 'Treatment' }.merge(xml_cell),
      'mappings' => [{ 'field' => 'surgeon', 'array' => array }.compact_blank] }
  end

  # [klass, mapped fields, raw fields] per record.
  def records(columns, **options)
    table = NdrImport::Xml::Table.new(options.merge(columns: columns))
    table.transform(Nokogiri::XML(XML).root.xpath('Record')).map do |klass, fields, _index|
      [klass, fields.except(:rawtext), fields[:rawtext]]
    end
  end

  # The rows array: true gives, whether its xml_cell settings are implied or given.
  def expected_rows
    [
      ['CosdRecord', { 'id' => 'REC-1', 'planned' => %w[01 02 05] },
       { 'id' => 'REC-1', 'plannedcancertreatmenttype' => %w[01 02 05] }],
      ['CosdTreatment#1', { 'start' => '2024-02-01', 'surgeon' => %w[C111] },
       { 'start' => '2024-02-01', 'surgeon' => %w[C111] }],
      ['CosdTreatment#2', { 'start' => '2024-03-01', 'surgeon' => %w[C222 C444] },
       { 'start' => '2024-03-01', 'surgeon' => %w[C222 C444] }],
      ['CosdRecord', { 'id' => 'REC-2', 'planned' => %w[06] },
       { 'id' => 'REC-2', 'plannedcancertreatmenttype' => %w[06] }],
      ['CosdTreatment', { 'start' => '2024-04-01', 'surgeon' => %w[C555 C666] },
       { 'start' => '2024-04-01', 'surgeon' => %w[C555 C666] }]
    ]
  end

  test 'array: true lands every occurrence in one list on its row, in document order, mapped and raw' do
    # A single occurrence is a one-item list, and a blank one is dropped, as ndr_import drops blanks.
    assert_equal expected_rows, records([ID, planned, START, surgeon])
  end

  test 'array: true gives the same rows as the xml_cell settings it implies, given explicitly' do
    columns = [ID, planned(xml_cell: { 'build_new_record' => false }), START,
               surgeon(xml_cell: { 'multiple' => true })]

    assert_equal expected_rows, records(columns)
  end

  test 'a list directly in the record ignores multiple: true' do
    assert_equal expected_rows, records([ID, planned(xml_cell: { 'multiple' => true }), START, surgeon])
  end

  test 'build_new_record given on an array column wins over the implied one' do
    rows = records([ID, planned(xml_cell: { 'build_new_record' => true }), START, surgeon])

    assert_equal([['CosdRecord#1', { 'planned' => %w[01] }, { 'plannedcancertreatmenttype' => %w[01] }],
                  ['CosdRecord#2', { 'planned' => %w[02] }, { 'plannedcancertreatmenttype' => %w[02] }],
                  ['CosdRecord#3', { 'planned' => %w[05] }, { 'plannedcancertreatmenttype' => %w[05] }]],
                 rows.first(3))
  end

  test 'multiple given on an array column in a section wins over the implied one' do
    rows = records([ID, planned, START, surgeon(xml_cell: { 'multiple' => false })])

    # REC-2's one Treatment is numbered by its surgeons, so each surgeon is a row (without its start).
    assert_equal([['CosdTreatment#1', { 'surgeon' => %w[C555] }, { 'surgeon' => %w[C555] }],
                  ['CosdTreatment#2', { 'surgeon' => %w[C666] }, { 'surgeon' => %w[C666] }]],
                 rows.last(2))
  end

  test 'a list directly in the record, without array: true, is left to ndr_import: a record per repeat' do
    rows = records([ID, planned(array: nil), START, surgeon])

    assert_equal([['CosdRecord#1', { 'planned' => '01' }, { 'plannedcancertreatmenttype[1]' => '01' }],
                  ['CosdRecord#2', { 'planned' => '02' }, { 'plannedcancertreatmenttype[2]' => '02' }],
                  ['CosdRecord#3', { 'planned' => '05' }, { 'plannedcancertreatmenttype[3]' => '05' }]],
                 rows.first(3))
    assert_equal ['CosdRecord', { 'id' => 'REC-2', 'planned' => '06' }, { 'id' => 'REC-2', 'plannedcancertreatmenttype' => '06' }],
                 rows[5]
  end

  test 'a list in a section, without array: true, is left to ndr_import: the last occurrence wins' do
    rows = records([ID, planned, START, surgeon(array: nil)])

    assert_equal ['CosdTreatment#2', { 'start' => '2024-03-01', 'surgeon' => 'C444' },
                  { 'start' => '2024-03-01', 'surgeon[1]' => 'C222', 'surgeon[2]' => '', 'surgeon[3]' => 'C444' }],
                 rows[2]
    assert_equal([['CosdTreatment#1', { 'surgeon' => 'C555' }, { 'surgeon[1]' => 'C555' }],
                  ['CosdTreatment#2', { 'surgeon' => 'C666' }, { 'surgeon[2]' => 'C666' }]],
                 rows.last(2))
  end

  test 'with a table-level klass, every list is on the one row per record' do
    columns = [ID, planned, START, surgeon].map { _1.except('klass') }

    assert_equal [{ 'id' => 'REC-1', 'start' => '2024-03-01', 'planned' => %w[01 02 05], 'surgeon' => %w[C111 C222 C444] },
                  { 'id' => 'REC-2', 'start' => '2024-04-01', 'planned' => %w[06], 'surgeon' => %w[C555 C666] }],
                 records(columns, klass: 'CosdRecord').map(&:second)
  end

  test 'an element repeated directly in the record, with no xml_cell, is a list with array: true and a record each without' do
    records = Nokogiri::XML('<x><r><code>a</code><v>1</v><v>2</v></r></x>').root.xpath('r')
    columns = ->(array) { [{ 'column' => 'code', 'mappings' => [{ 'field' => 'code' }] }, { 'column' => 'v', 'mappings' => [{ 'field' => 'v', 'array' => array }.compact] }] }
    transform = ->(array) { NdrImport::Xml::Table.new(klass: 'R', columns: columns.call(array)).transform(records).map { _2 } }

    # ndr_import itself fails here (NoMethodError) for want of an xml_cell, with or without array: true.
    assert_equal [{ 'code' => 'a', 'v' => %w[1 2], rawtext: { 'code' => 'a', 'v' => %w[1 2] } }], transform.call(true)
    assert_equal({ 'code' => 'a', 'v' => '2' }, transform.call(nil).first.except(:rawtext))
  end
end
