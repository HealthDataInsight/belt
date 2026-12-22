require 'test_helper'

class NdrImportXmlArraysTest < ActiveSupport::TestCase
  PLANNED = { 'column' => 'PlannedCancerTreatmentType', 'klass' => 'CosdRecord',
              'xml_cell' => { 'relative_path' => 'CancerCarePlan', 'attribute' => 'code',
                              'multiple' => true, 'build_new_record' => false } }.freeze

  XML = <<~XML.freeze
    <Records>
      <Record>
        <Id>REC-1</Id>
        <CancerCarePlan>
          <PlannedCancerTreatmentType code="01"/>
          <PlannedCancerTreatmentType code="02"/>
          <PlannedCancerTreatmentType code="05"/>
        </CancerCarePlan>
      </Record>
      <Record>
        <Id>REC-2</Id>
        <CancerCarePlan><PlannedCancerTreatmentType code="06"/></CancerCarePlan>
      </Record>
    </Records>
  XML

  def records(planned_mapping)
    columns = [{ 'column' => 'Id', 'klass' => 'CosdRecord', 'mappings' => [{ 'field' => 'id' }] },
               PLANNED.merge('mappings' => [planned_mapping])]
    table = NdrImport::Xml::Table.new(columns: columns)
    table.transform(Nokogiri::XML(XML).xpath('//Record')).map { |klass, fields, _index| [klass, fields.except(:rawtext)] }
  end

  test 'array: true lands every occurrence in one field, in document order' do
    assert_equal [['CosdRecord', { 'id' => 'REC-1', 'planned' => %w[01 02 05] }],
                  ['CosdRecord', { 'id' => 'REC-2', 'planned' => %w[06] }]],
                 records({ 'field' => 'planned', 'array' => true })
  end

  test 'a field without array: true keeps one value, as ndr_import does' do
    assert_equal [['CosdRecord', { 'id' => 'REC-1', 'planned' => '05' }],
                  ['CosdRecord', { 'id' => 'REC-2', 'planned' => '06' }]],
                 records({ 'field' => 'planned' })
  end
end
