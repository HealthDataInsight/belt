require 'test_helper'

class SqlglotLineageTest < ActiveSupport::TestCase
  test 'one SELECT per klass, from the mapping logical source to its logical table, whatever the source file' do
    queries = queries_for('examples/01_simple.csv.yml', 'one.csv')

    assert_equal queries, queries_for('examples/01_simple.csv.yml', 'other.csv')
    assert_equal({ 'Patient' => [
                   'belt."01_simple_csv".patient',
                   'SELECT BELT_TRANSFORM("NHS Number", \'clean: :nhsnumber\') AS "nhsnumber", ' \
                   'BELT_MERGE(BELT_TRANSFORM("Surname", \'join: " "\'), BELT_TRANSFORM("Forename", \'join: " "\')) ' \
                   'AS "full_name", BELT_TRANSFORM("Date of Birth", \'format: "dd/mm/yyyy"\') AS "date_of_birth" ' \
                   'FROM belt_source."01_simple_csv"."01_simple_csv"'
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
                   SqlglotLineage.queries(Import.new(mapping, 'in.csv', 'out', 'csv')))
    end
  end

  test 'quotes are escaped, and a field with no source column is BELT_GENERATED()' do
    assert_equal %(SELECT BELT_GENERATED() AS "row_identifier", BELT_TRANSFORM("a""b", 'map: ''x''') AS "f" FROM s),
                 SqlglotLineage.query('s', %w[row_identifier f],
                                      'f' => [{ 'field' => 'a"b', 'transformations' => [{ 'description' => "map: 'x'" }] }])
  end

  private

  def queries_for(mapping, source)
    SqlglotLineage.queries(Import.new(Rails.root.join(mapping), source, 'out', 'csv'))
  end
end
