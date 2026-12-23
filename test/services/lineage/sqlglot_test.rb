require 'test_helper'

module Lineage
  class SqlglotTest < ActiveSupport::TestCase
    test 'one SELECT per klass, from the mapping logical source to its logical table, whatever the source file' do
      queries = queries_for('examples/01_basic_csv.yml', 'one.csv')

      assert_equal queries, queries_for('examples/01_basic_csv.yml', 'other.csv')
      assert_equal({ 'Patient' => [
                     'belt."01_basic_csv".patient',
                     'SELECT BELT_TRANSFORM("NHS Number", \'clean: :nhsnumber\') AS "nhsnumber", ' \
                     'BELT_MERGE(BELT_TRANSFORM("Surname", \'join: " "\'), BELT_TRANSFORM("Forename", \'join: " "\')) ' \
                     'AS "full_name", BELT_TRANSFORM("Date of Birth", \'format: "dd/mm/yyyy"\') AS "date_of_birth" ' \
                     'FROM belt_source."01_basic_csv"."01_basic_csv"'
                   ] }, queries)
    end

    test 'the table is per mapping file, the source names the canonical_name, and a namespaced klass is flattened' do
      Dir.mktmpdir do |dir|
        mapping = File.join(dir, 'Trust-A.yml').tap do |path|
          File.write(path, YAML.dump('canonical_name' => 'Pathology', 'klass' => 'Rtds::TreatmentKlass',
                                     'columns' => [{ 'column' => 'sex', 'mappings' => [{ 'field' => 'sex' }] }]))
        end

        assert_equal({ 'Rtds::TreatmentKlass' => ['belt.trust_a.rtds_treatment_klass',
                                                  'SELECT "sex" AS "sex" FROM belt_source.pathology.trust_a'] },
                     Sqlglot.queries(Import.new(mapping, 'in.csv', 'out', 'csv')))
      end
    end

    test 'the virtual :filename column keeps its colon, apart from a real column called filename' do
      Dir.mktmpdir do |dir|
        mapping = File.join(dir, 'm.yml').tap do |path|
          File.write(path, YAML.dump('klass' => 'Patient', 'header_lines' => 1,
                                     'columns' => [{ 'column' => :filename, 'mappings' => [{ 'field' => 'source_blob' }] },
                                                   { 'column' => 'filename', 'mappings' => [{ 'field' => 'sent_as' }] }]))
        end

        assert_equal 'SELECT ":filename" AS "source_blob", "filename" AS "sent_as" FROM belt_source.m.m',
                     Sqlglot.queries(Import.new(mapping, 'in.csv', 'out', 'csv'))['Patient'].last
      end
    end

    test 'an array: true field is transformed, its repeats gathered into a list' do
      assert_equal %(SELECT "Id" AS "id", BELT_TRANSFORM("PlannedCancerTreatmentType", 'array: true') AS "planned" ) +
                   'FROM belt_source."05_xml_arrays"."05_xml_arrays"',
                   Sqlglot.queries(Import.new(Rails.root.join('examples/05_xml_arrays.yml'), 'x.xml', 'out', 'jsonl'))['CosdRecord'].last
    end

    test 'quotes are escaped, and a field with no source column is BELT_GENERATED()' do
      assert_equal %(SELECT BELT_GENERATED() AS "row_identifier", BELT_TRANSFORM("a""b", 'map: ''x''') AS "f" FROM s),
                   Sqlglot.query('s', %w[row_identifier f],
                                 'f' => [{ 'field' => 'a"b', 'transformations' => [{ 'description' => "map: 'x'" }] }])
    end

    private

    def queries_for(mapping, source)
      Sqlglot.queries(Import.new(Rails.root.join(mapping), source, 'out', 'csv'))
    end
  end
end
