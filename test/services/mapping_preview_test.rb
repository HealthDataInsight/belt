require "test_helper"

class MappingPreviewTest < ActiveSupport::TestCase
  MAPPING = <<~YAML
    klass: Patient
    header_lines: 1
    columns:
      - column: NHS Number
        mappings:
          - field: nhsnumber
      - column: Date of Birth
        mappings:
          - field: date_of_birth
            format: dd/mm/yyyy
  YAML

  test "transforms rows according to the mapping" do
    source = "NHS Number,Date of Birth\n1234567890,04/07/1985\n"

    result = MappingPreview.call(source: source, mapping_yaml: MAPPING)

    assert_nil result.error
    assert_equal %w[nhsnumber date_of_birth], result.columns
    assert_equal 1, result.rows.size
    assert_equal "Patient", result.rows.first.klass
    assert_equal "1234567890", result.rows.first.fields["nhsnumber"]
    assert_equal Date.new(1985, 7, 4), result.rows.first.fields["date_of_birth"].to_date
  end

  test "surfaces a header mismatch as an error instead of raising" do
    source = "WRONG,HEADER\n1,2\n"

    result = MappingPreview.call(source: source, mapping_yaml: MAPPING)

    assert_includes result.error, "Header is not valid"
    assert_empty result.rows
  end

  test "surfaces an invalid mapping definition as an error" do
    result = MappingPreview.call(source: "a,b\n1,2\n", mapping_yaml: "not_columns: true")

    assert_includes result.error, "columns"
  end
end
