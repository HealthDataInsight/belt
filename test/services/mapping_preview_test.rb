require "test_helper"

class MappingPreviewTest < ActiveSupport::TestCase
  MAPPING = {
    "klass" => "Patient",
    "header_lines" => 1,
    "columns" => [
      { "column" => "NHS Number", "mappings" => [{ "field" => "nhsnumber", "clean" => "nhsnumber" }] },
      { "column" => "Date of Birth", "mappings" => [{ "field" => "date_of_birth", "format" => "dd/mm/yyyy" }] }
    ]
  }.freeze

  test "transforms rows according to the mapping, coercing clean into a Symbol" do
    source = "NHS Number,Date of Birth\n123 456 7890,04/07/1985\n"

    result = MappingPreview.call(source: source, mapping: MAPPING)

    assert_nil result.error
    assert_equal %w[nhsnumber date_of_birth], result.columns
    assert_equal 1, result.rows.size
    assert_equal "Patient", result.rows.first.klass
    assert_equal "1234567890", result.rows.first.fields["nhsnumber"]
    assert_equal Date.new(1985, 7, 4), result.rows.first.fields["date_of_birth"].to_date
  end

  test "builds a map replacement hash from the 'from -> to' textarea format" do
    mapping = {
      "columns" => [
        { "column" => "Sex", "mappings" => [{ "field" => "sex", "map" => "M -> 1\nF -> 2" }] }
      ]
    }

    result = MappingPreview.call(source: "Sex\nF\n", mapping: mapping, delimiter: ",")

    assert_nil result.error
    assert_equal "2", result.rows.first.fields["sex"]
  end

  test "priority picks the lowest-priority present value when two columns map to the same field" do
    mapping = {
      "columns" => [
        { "column" => "ClinicianName", "mappings" => [{ "field" => "consultantcode", "priority" => "1" }] },
        { "column" => "ClinicianCode", "mappings" => [{ "field" => "consultantcode", "priority" => "0" }] }
      ]
    }

    result = MappingPreview.call(source: "ClinicianName,ClinicianCode\nDr Smith,C123\n", mapping: mapping, delimiter: ",")

    assert_nil result.error
    assert_equal "C123", result.rows.first.fields["consultantcode"]
  end

  test "joins two columns into one field with a space separator, skipping blanks by default" do
    mapping = {
      "columns" => [
        { "column" => "Forename1", "mappings" => [{ "field" => "forenames", "order" => "1", "join" => " " }] },
        { "column" => "Forename2", "mappings" => [{ "field" => "forenames", "order" => "2", "join" => " " }] }
      ]
    }

    result = MappingPreview.call(source: "Forename1,Forename2\nJohn,James\nAnne,\n", mapping: mapping, delimiter: ",")

    assert_nil result.error
    assert_equal "John James", result.rows[0].fields["forenames"]
    assert_equal "Anne", result.rows[1].fields["forenames"], "blank middle name should be compacted out, not leave a trailing space"
  end

  test "keep_blank_values keeps a blank column instead of compacting it out when joining" do
    mapping = {
      "columns" => [
        { "column" => "Forename1", "mappings" => [{ "field" => "forenames", "order" => "1", "join" => " ", "keep_blank_values" => "1" }] },
        { "column" => "Forename2", "mappings" => [{ "field" => "forenames", "order" => "2", "join" => " ", "keep_blank_values" => "1" }] }
      ]
    }

    result = MappingPreview.call(source: "Forename1,Forename2\nAnne,\n", mapping: mapping, delimiter: ",")

    assert_nil result.error
    assert_equal "Anne ", result.rows.first.fields["forenames"]
  end

  test "zips two split lists from different columns into one field" do
    mapping = {
      "columns" => [
        { "column" => "Codes", "mappings" => [{ "field" => "drugs", "zip_order" => "1", "split_char" => ";" }] },
        { "column" => "Doses", "mappings" => [{ "field" => "drugs", "zip_order" => "2" }] }
      ]
    }

    result = MappingPreview.call(source: "Codes,Doses\nA10;B20,5mg;10mg\n", mapping: mapping, delimiter: ",")

    assert_nil result.error
    assert_equal [%w[A10 5mg], %w[B20 10mg]], result.rows.first.fields["drugs"]
  end

  test "decode_base64 decodes the raw value before any field mapping sees it" do
    mapping = {
      "columns" => [
        { "column" => "Blob", "decode_base64" => "1", "mappings" => [{ "field" => "text" }] }
      ]
    }
    encoded = Base64.encode64("Hello NHS")

    result = MappingPreview.call(source: "Blob\n#{encoded}", mapping: mapping, delimiter: ",")

    assert_nil result.error
    assert_equal "Hello NHS", result.rows.first.fields["text"]
  end

  test "do_not_capture skips a column entirely, even if it has field mappings" do
    mapping = {
      "columns" => [
        { "column" => "Secret", "do_not_capture" => "1", "mappings" => [{ "field" => "secret" }] },
        { "column" => "Name", "mappings" => [{ "field" => "name" }] }
      ]
    }

    result = MappingPreview.call(source: "Secret,Name\nshh,Jane\n", mapping: mapping, delimiter: ",")

    assert_nil result.error
    assert_equal %w[name], result.columns
    assert_equal "Jane", result.rows.first.fields["name"]
  end

  test "coerces a String header_lines (as submitted by the form) into an Integer" do
    mapping = MAPPING.merge("header_lines" => "1")

    result = MappingPreview.call(source: "NHS Number,Date of Birth\n1234567890,04/07/1985\n", mapping: mapping)

    assert_nil result.error
    assert_equal 1, result.rows.size
  end

  test "surfaces a header mismatch as an error instead of raising" do
    source = "WRONG,HEADER\n1,2\n"

    result = MappingPreview.call(source: source, mapping: MAPPING)

    assert_includes result.error, "Header is not valid"
    assert_empty result.rows
  end

  test "surfaces a missing columns list as an error" do
    result = MappingPreview.call(source: "a,b\n1,2\n", mapping: { "klass" => "Patient" })

    assert_includes result.error, "column"
  end
end
