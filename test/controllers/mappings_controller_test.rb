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

  test "a yaml-tab request with invalid YAML surfaces an error instead of crashing" do
    post preview_path, params: { active_tab: "yaml", source: "A\n1\n", mapping_yaml: "not: valid: yaml: [" },
                        headers: TURBO_STREAM_HEADERS

    assert_response :success
    assert_match "Invalid YAML", response.body
  end
end
