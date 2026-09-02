require "test_helper"

class MappingDraftTest < ActiveSupport::TestCase
  test "proposes field mappings for recognisable columns and leaves the rest unmapped" do
    source = <<~CSV
      NHS Number,Surname,Sex,Postcode,Date of Birth,Admitted
      111 111 1111,Doe,F,CB22 3AD,04/07/1985,19850704
      987-654-3210,Smith,M,SW1A 1AA,23/12/1990,19901223
      2345678909,Fossil,,,17/11/1978,
    CSV

    draft = MappingDraft.call(source: source)

    assert_equal 1, draft["header_lines"]
    assert_equal %w[NHS\ Number Surname Sex Postcode Date\ of\ Birth Admitted], draft["columns"].map { |c| c["column"] }
    assert_equal [ { "field" => "nhs_number", "clean" => :nhsnumber } ], draft["columns"][0]["mappings"]
    assert_nil draft["columns"][1]["mappings"]
    assert_equal [ { "field" => "sex", "clean" => :sex } ], draft["columns"][2]["mappings"]
    assert_equal [ { "field" => "postcode", "clean" => :postcode } ], draft["columns"][3]["mappings"]
    assert_equal [ { "field" => "date_of_birth", "format" => "dd/mm/yyyy" } ], draft["columns"][4]["mappings"]
    assert_equal [ { "field" => "admitted", "format" => "yyyymmdd" } ], draft["columns"][5]["mappings"]
  end

  test "a column below the confidence threshold is left unmapped" do
    rows = ([ "1111111111" ] * 49 + [ "1234567890" ]).join("\n") # exactly 98% valid (one bad check digit in fifty) -- needs to be over
    draft = MappingDraft.call(source: "NHS Number,Other\n#{rows.gsub(/$/, ',x')}\n")

    assert_nil draft["columns"][0]["mappings"]
  end

  test "a column of bare 1s and 2s is not assumed to be sex" do
    draft = MappingDraft.call(source: "Code,Flag\n1,2\n2,1\n1,1\n")

    assert draft["columns"].none? { |c| c.key?("mappings") }
  end

  test "returns nil for something that isn't a table" do
    assert_nil MappingDraft.call(source: "just some prose\nwith no delimiters\n")
    assert_nil MappingDraft.call(source: "")
  end
end
