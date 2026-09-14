require "test_helper"

class MappingsControllerTest < ActionDispatch::IntegrationTest
  TURBO_STREAM_HEADERS = { "Accept" => "text/vnd.turbo-stream.html" }.freeze

  test "a form-tab request resyncs the yaml pane, and leaves the form fields alone" do
    post preview_path, params: {
      active_tab: "form", source: "A\n1\n",
      mapping: { klass: "Patient", columns: { "0" => { column: "A", mappings: { "0" => { field: "a" } } } } }
    }, headers: TURBO_STREAM_HEADERS

    assert_response :success
    assert_match(/<turbo-stream action="update" target="mapping_yaml_pane">/, response.body)
    assert_no_match(/<turbo-stream action="replace" target="mapping_fields">/, response.body)
    assert_match "klass: Patient", response.body
  end

  test "a yaml-tab request with valid tabular YAML replaces the form fields, and leaves the yaml pane alone" do
    yaml = <<~YAML
      klass: Foo
      columns:
      - column: A
        mappings:
        - field: a
    YAML

    post preview_path, params: { active_tab: "yaml", source: "A\n1\n", mapping_yaml: yaml }, headers: TURBO_STREAM_HEADERS

    assert_response :success
    assert_match(/<turbo-stream action="replace" target="mapping_fields">/, response.body)
    assert_no_match(/<turbo-stream action="update" target="mapping_yaml_pane">/, response.body)
    assert_match 'value="Foo"', response.body
  end

  test "a yaml-tab request with a non-tabular start_line_pattern switches the rebuilt fields' mapping_type" do
    yaml = <<~YAML
      start_line_pattern: !ruby/regexp /^---$/
      columns:
      - column: id
        non_tabular_cell:
          lines: 0
          capture: !ruby/regexp /(\\d+)/
        mappings:
        - field: id
    YAML

    post preview_path, params: { active_tab: "yaml", source: "---\n1\n", mapping_yaml: yaml }, headers: TURBO_STREAM_HEADERS

    assert_response :success
    assert_match(/<option selected="selected" value="non_tabular">/, response.body)
    assert_match 'value="^---$"', response.body
  end

  test "a yaml-tab request with a column's unpack_pattern switches the rebuilt fields' mapping_type to fixed_width" do
    yaml = <<~YAML
      klass: Patient
      columns:
      - column: code
        unpack_pattern: a5
        mappings:
        - field: code
    YAML

    post preview_path, params: { active_tab: "yaml", source: "RGT01\n", mapping_yaml: yaml }, headers: TURBO_STREAM_HEADERS

    assert_response :success
    assert_match(/<option selected="selected" value="fixed_width">/, response.body)
    assert_match 'value="a5"', response.body
  end

  test "a form-tab fixed-width preview unpacks each raw line at its column widths" do
    post preview_path, params: {
      active_tab: "form", source: "RGT01Mouse     \n",
      mapping: {
        mapping_type: "fixed_width", klass: "Patient",
        columns: {
          "0" => { column: "code", unpack_pattern: "a5", mappings: { "0" => { field: "code" } } },
          "1" => { column: "name", unpack_pattern: "a10", mappings: { "0" => { field: "name" } } }
        }
      }
    }, headers: TURBO_STREAM_HEADERS

    assert_response :success
    assert_match "RGT01", response.body
    assert_match "Mouse", response.body
  end

  test "a yaml-tab request with invalid YAML surfaces an error instead of crashing" do
    post preview_path, params: { active_tab: "yaml", source: "A\n1\n", mapping_yaml: "not: valid: yaml: [" },
                        headers: TURBO_STREAM_HEADERS

    assert_response :success
    assert_match "Invalid YAML", response.body
  end

  test "a tabular preview's captured pane says highlighting isn't available, with no marks" do
    post preview_path, params: {
      active_tab: "form", source: "A\n1\n",
      mapping: { klass: "Patient", columns: { "0" => { column: "A", mappings: { "0" => { field: "a" } } } } }
    }, headers: TURBO_STREAM_HEADERS

    assert_response :success
    assert_match "Highlighting is only available for non-tabular mappings.", response.body
    assert_no_match "captured-mark", response.body
  end

  test "a non-tabular preview's captured pane shows line numbers and dim-highlights every capture" do
    post preview_path, params: {
      active_tab: "form", source: "---\n42\n",
      mapping: {
        mapping_type: "non_tabular", start_line_pattern: "\\A---\\z", end_in_a_record: "1",
        columns: {
          "0" => { column: "id", non_tabular_lines_from: "0", non_tabular_capture: "(\\d+)",
                    mappings: { "0" => { field: "id" } } }
        }
      }
    }, headers: TURBO_STREAM_HEADERS

    assert_response :success
    # "42" is line 0 of its own record (non_tabular_cell.lines: 0), even though it's line 1 of
    # the whole source -- the separator line above it (line 0) isn't part of any record.
    assert_match(/<span[^>]*>0<\/span>/, response.body)
    assert_match(/<mark[^>]*class="captured-mark"[^>]*>42<\/mark>/, response.body)
  end

  test "dropping a zip file onto the source panel unpacks its first entry as plain text" do
    file = fixture_file_upload("source.zip", "application/zip")

    post unpack_path, params: { file: file }

    assert_response :success
    assert_equal "A,B\n1,2\n", response.body
  end

  test "dropping a 7z file onto the source panel unpacks its first entry as plain text" do
    file = fixture_file_upload("source.7z", "application/x-7z-compressed")

    post unpack_path, params: { file: file }

    assert_response :success
    assert_equal "A,B\n1,2\n", response.body
  end

  test "dropping a corrupt zip file surfaces an unpack error instead of crashing" do
    file = fixture_file_upload("source.zip", "application/zip")
    File.write(file.path, "not a zip file")

    post unpack_path, params: { file: file }

    assert_response :unprocessable_entity
    assert_match "Couldn't unpack", response.body
  end

  test "a drop onto an empty mapping drafts one from the column data and resyncs both panes" do
    post preview_path, params: {
      active_tab: "form", draft_mapping: "1", source: "NHS Number,Surname\n111 111 1111,Doe\n",
      mapping_yaml: "columns: []\n"
    }, headers: TURBO_STREAM_HEADERS

    assert_response :success
    assert_match(/<turbo-stream action="replace" target="mapping_fields">/, response.body)
    assert_match(/<turbo-stream action="update" target="mapping_yaml_pane">/, response.body)
    assert_match "standard_mapping: nhsnumber", response.body
    assert_match 'value="Surname"', response.body
    assert_match "1111111111", response.body
  end

  test "a drop onto an existing mapping leaves it alone" do
    post preview_path, params: {
      active_tab: "form", draft_mapping: "1", source: "NHS Number,Surname\n111 111 1111,Doe\n",
      mapping: { columns: { "0" => { column: "NHS Number", mappings: { "0" => { field: "id" } } } } }
    }, headers: TURBO_STREAM_HEADERS

    assert_response :success
    assert_no_match(/<turbo-stream action="replace" target="mapping_fields">/, response.body)
    assert_no_match "standard_mapping: nhsnumber", response.body
  end

  test "selecting New in the examples dropdown loads a blank canvas" do
    get root_path, params: { example: "" }

    assert_response :success
    assert_select "option[value=''][selected]", "New"
    assert_select "textarea#source" do |textareas|
      assert_equal "", textareas.first.text.strip
    end
  end

  test "New is the default on first load, with no example param" do
    get root_path

    assert_response :success
    assert_select "option[value=''][selected]", "New"
  end
end
