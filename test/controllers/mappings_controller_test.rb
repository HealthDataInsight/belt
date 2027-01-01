require 'test_helper'

class MappingsControllerTest < ActionDispatch::IntegrationTest
  TURBO_STREAM_HEADERS = { 'Accept' => 'text/vnd.turbo-stream.html' }.freeze
  TABULAR_FORM_PARAMS = {
    active_tab: 'form', source: "A\n1\n",
    mapping: { klass: 'Patient', columns: { '0' => { column: 'A', mappings: { '0' => { field: 'a' } } } } }
  }.freeze

  test 'a form-tab request resyncs the yaml pane, and leaves the form fields alone' do
    post preview_path, params: TABULAR_FORM_PARAMS, headers: TURBO_STREAM_HEADERS

    assert_response :success
    assert_match(/<turbo-stream action="update" target="mapping_yaml_pane">/, response.body)
    assert_no_match(/<turbo-stream action="replace" target="mapping_fields">/, response.body)
    assert_match 'klass: Patient', response.body
  end

  # What the browser would send next: the YAML and baseline_keys as the last response left them.
  def preview_form(columns, previous = {})
    post preview_path, params: { active_tab: 'form', source: "A\n1\n", mapping: { klass: 'P', columns: columns }, **previous },
                       headers: TURBO_STREAM_HEADERS
    assert_response :success
    fields = Nokogiri::HTML5.fragment(response.body.gsub(%r{</?template>}, ''))
    keys = fields.css('input[name^=baseline_keys]').to_h { [_1['name'][/\[(.*)\]/, 1], _1['value']] }
    { mapping_yaml: fields.at_css('textarea').text.delete_prefix("\n"), baseline_keys: keys }
  end

  test 'options the form has no field for stay with their column and field on every preview after a removal' do
    field = ->(name) { { 'field' => name, 'map' => { 'x' => name } } }
    yaml = YAML.dump('klass' => 'P', 'columns' => [
                       { 'column' => 'A', 'rawtext_name' => 'raw_a', 'mappings' => [field['a']] },
                       { 'column' => 'B', 'rawtext_name' => 'raw_b', 'mappings' => [field['b1'], field['b2'], field['b3']] },
                       { 'column' => 'C', 'rawtext_name' => 'raw_c', 'mappings' => [field['c']] }
                     ])
    # A and b1 removed, a blank column added: the other rows keep the keys they were rendered with
    form = { '1' => { column: 'B', mappings: { '1' => { field: 'b2' }, '2' => { field: 'b3' } } },
             '2' => { column: 'C', mappings: { '0' => { field: 'c' } } }, '3' => { column: '' } }
    expected = [{ 'column' => 'B', 'rawtext_name' => 'raw_b', 'mappings' => [field['b2'], field['b3']] },
                { 'column' => 'C', 'rawtext_name' => 'raw_c', 'mappings' => [field['c']] }]

    previous = { mapping_yaml: yaml }
    3.times do
      previous = preview_form(form, previous)
      assert_equal expected, YAML.safe_load(previous[:mapping_yaml])['columns']
    end

    # B removed too, and the blank column named: it's new, so it takes no other column's options
    form = form.except('1').merge('3' => { column: 'D', mappings: { '1000' => { field: 'd' } } })
    2.times do
      previous = preview_form(form, previous)
      assert_equal [expected.last, { 'column' => 'D', 'mappings' => [{ 'field' => 'd' }] }],
                   YAML.safe_load(previous[:mapping_yaml])['columns']
    end
  end

  test 'a response that renders the form afresh clears the baseline keys' do
    post preview_path, params: { active_tab: 'yaml', source: "A\n1\n", mapping_yaml: "columns:\n- column: A\n", baseline_keys: { '2' => '0' } },
                       headers: TURBO_STREAM_HEADERS

    assert_match 'target="baseline_keys"', response.body
    assert_no_match(/name="baseline_keys/, response.body)
  end

  test 'a dropped tab-separated file is drafted and previewed with the Tab delimiter' do
    post preview_path, params: { active_tab: 'form', draft_mapping: '1', delimiter: "\t", source: "Name\tDOB\nAnn\t01/02/2003\n",
                                 mapping_yaml: "columns: []\n" }, headers: TURBO_STREAM_HEADERS

    assert_response :success
    assert_match "<option selected=\"selected\" value=\"\t\">Tab</option>", response.body
    assert_match 'field: dob', response.body
    assert_match '2003', response.body[/target="output".*?turbo-stream>/m]
  end

  test 'a yaml-tab request with valid tabular YAML replaces the form fields, and leaves the yaml pane alone' do
    yaml = <<~YAML
      klass: Foo
      columns:
      - column: A
        mappings:
        - field: a
    YAML

    post preview_path, params: { active_tab: 'yaml', source: "A\n1\n", mapping_yaml: yaml }, headers: TURBO_STREAM_HEADERS

    assert_response :success
    assert_match(/<turbo-stream action="replace" target="mapping_fields">/, response.body)
    assert_no_match(/<turbo-stream action="update" target="mapping_yaml_pane">/, response.body)
    assert_match 'value="Foo"', response.body
  end

  test 'a yaml-tab request with a scalar map or replace, or a regexp replace, rebuilds the form instead of failing' do
    yaml = <<~YAML
      klass: Foo
      columns:
      - column: A
        mappings:
        - field: a
          map: M -> Male
        - field: b
          replace: M -> Male
        - field: c
          replace:
          - !ruby/regexp /\AM/: Male
    YAML

    post preview_path, params: { active_tab: 'yaml', source: "A\nM\n", mapping_yaml: yaml }, headers: TURBO_STREAM_HEADERS

    assert_response :success
    assert_match "has rules the form can't show", response.body
    assert_match '<option selected="selected" value="regexp">Regular Expression</option>', response.body
  end

  test 'a form-tab replace row writes an anchored replace rule and applies it' do
    replace = { '0' => { from: 'm', match: 'exact_ignore_case', to: 'Male' } }
    params = TABULAR_FORM_PARAMS.deep_merge(source: "A\nM\n", mapping: { columns: { '0' => { mappings: { '0' => { replace: replace } } } } })

    post preview_path, params: params, headers: TURBO_STREAM_HEADERS

    assert_response :success
    assert_match '!ruby/regexp /\Am\z/i', CGI.unescapeHTML(response.body)
    assert_match '>Male</td>', response.body
  end

  test "a form-tab regular expression that doesn't compile is sent back to be marked invalid" do
    replace = { '0' => { from: '(', match: 'regexp', to: 'x' }, '1' => { from: '(', match: 'exact', to: 'z' } }
    params = TABULAR_FORM_PARAMS.deep_merge(mapping: { columns: { '0' => { mappings: { '0' => { replace: replace } } } } })

    post preview_path, params: params, headers: TURBO_STREAM_HEADERS

    assert_response :success
    assert_match 'data-invalid-replace-patterns-value="["("]"', CGI.unescapeHTML(response.body)
    assert_match '!ruby/regexp /\A\(\z/: z', CGI.unescapeHTML(response.body)
  end

  test "a yaml-tab regexp that doesn't compile shows an error instead of failing" do
    yaml = "columns:\n- column: A\n  mappings:\n  - field: a\n    replace:\n    - !ruby/regexp /(/: x\n"

    post preview_path, params: { active_tab: 'yaml', source: "A\n1\n", mapping_yaml: yaml }, headers: TURBO_STREAM_HEADERS

    assert_response :success
    assert_match 'Invalid YAML: end pattern with unmatched parenthesis', response.body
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

    post preview_path, params: { active_tab: 'yaml', source: "---\n1\n", mapping_yaml: yaml }, headers: TURBO_STREAM_HEADERS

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

    post preview_path, params: { active_tab: 'yaml', source: "RGT01\n", mapping_yaml: yaml }, headers: TURBO_STREAM_HEADERS

    assert_response :success
    assert_match(/<option selected="selected" value="fixed_width">/, response.body)
    assert_match 'value="a5"', response.body
  end

  test 'a form-tab fixed-width preview unpacks each raw line at its column widths' do
    post preview_path, params: {
      active_tab: 'form', source: "RGT01Mouse     \n",
      mapping: {
        mapping_type: 'fixed_width', klass: 'Patient',
        columns: {
          '0' => { column: 'code', unpack_pattern: 'a5', mappings: { '0' => { field: 'code' } } },
          '1' => { column: 'name', unpack_pattern: 'a10', mappings: { '0' => { field: 'name' } } }
        }
      }
    }, headers: TURBO_STREAM_HEADERS

    assert_response :success
    assert_match 'RGT01', response.body
    assert_match 'Mouse', response.body
  end

  test 'a yaml-tab request with invalid YAML surfaces an error instead of crashing' do
    post preview_path, params: { active_tab: 'yaml', source: "A\n1\n", mapping_yaml: 'not: valid: yaml: [' },
                       headers: TURBO_STREAM_HEADERS

    assert_response :success
    assert_match 'Invalid YAML', response.body
  end

  test "a tabular preview's captured pane says highlighting isn't available, with no marks" do
    post preview_path, params: TABULAR_FORM_PARAMS, headers: TURBO_STREAM_HEADERS

    assert_response :success
    assert_match 'Highlighting is only available for non-tabular and XML mappings.', response.body
    assert_no_match 'captured-mark', response.body
  end

  test "a non-tabular preview's captured pane shows line numbers and dim-highlights every capture" do
    post preview_path, params: {
      active_tab: 'form', source: "---\n42\n",
      mapping: {
        mapping_type: 'non_tabular', start_line_pattern: '\\A---\\z', end_in_a_record: '1',
        columns: {
          '0' => { column: 'id', non_tabular_lines_from: '0', non_tabular_capture: '(\\d+)',
                   mappings: { '0' => { field: 'id' } } }
        }
      }
    }, headers: TURBO_STREAM_HEADERS

    assert_response :success
    # "42" is line 0 of its own record (non_tabular_cell.lines: 0), even though it's line 1 of
    # the whole source -- the separator line above it (line 0) isn't part of any record.
    assert_match(%r{<span[^>]*>0</span>}, response.body)
    assert_match(%r{<mark[^>]*class="captured-mark"[^>]*>42</mark>}, response.body)
  end

  test 'dropping a zip file onto the source panel unpacks its first entry as plain text' do
    file = fixture_file_upload('source.zip', 'application/zip')

    post source_upload_path, params: { file: file }

    assert_response :success
    assert_equal "A,B\n1,2\n", response.body
  end

  test 'dropping a 7z file onto the source panel unpacks its first entry as plain text' do
    file = fixture_file_upload('source.7z', 'application/x-7z-compressed')

    post source_upload_path, params: { file: file }

    assert_response :success
    assert_equal "A,B\n1,2\n", response.body
  end

  test 'dropping a corrupt zip file surfaces an unpack error instead of crashing' do
    file = fixture_file_upload('source.zip', 'application/zip')
    File.write(file.path, 'not a zip file')

    post source_upload_path, params: { file: file }

    assert_response :unprocessable_entity
    assert_match "Couldn't read", response.body
  end

  test 'dropping a 7z file whose entry would escape the scratch dir surfaces an error instead of crashing' do
    io = StringIO.new(+'')
    SevenZipRuby::Writer.open(io) { |szw| szw.add_data('unsafe', '../../../../unsafe.txt') }
    Tempfile.create(['unsafe', '.7z']) do |tmp|
      tmp.binmode
      tmp.write(io.string)
      tmp.flush
      file = Rack::Test::UploadedFile.new(tmp.path, 'application/x-7z-compressed', original_filename: 'unsafe.7z')

      post source_upload_path, params: { file: file }

      assert_response :unprocessable_entity
      assert_match "Couldn't read unsafe.7z", response.body
      assert_no_match Rails.root.to_s, response.body
      assert_not Rails.root.join('tmp/unsafe.txt').exist?
    end
  end

  test 'dropping an archive over the unpacking limits says why, as content too large' do
    inner = 'A'
    %w[a.csv 1.zip 2.zip 3.zip].each do |name|
      inner = Zip::OutputStream.write_buffer do |out|
        out.put_next_entry(name)
        out.write(inner)
      end.string
    end
    Tempfile.create(['nested', '.zip']) do |tmp|
      tmp.binmode
      tmp.write(inner)
      tmp.flush
      file = Rack::Test::UploadedFile.new(tmp.path, 'application/zip', original_filename: 'nested.zip')

      post source_upload_path, params: { file: file }

      assert_response :content_too_large
      assert_equal "Couldn't read nested.zip: it nests archives more than 3 deep.", response.body
    end
  end

  test 'posting a plain form field instead of a file is a bad request, not a server error' do
    post source_upload_path, params: { file: 'x' }

    assert_response :bad_request

    post source_upload_path

    assert_response :bad_request
  end

  test 'dropping a file with non-UTF-8 bytes (e.g. Windows-1252) scrubs them instead of crashing' do
    Tempfile.create(['non_utf8', '.csv']) do |tmp|
      tmp.binmode
      tmp.write("H\n".b + "caf\xE9,1\n".b)
      tmp.flush
      file = Rack::Test::UploadedFile.new(tmp.path, 'text/csv', original_filename: 'non_utf8.csv')

      post source_upload_path, params: { file: file }

      assert_response :success
      assert response.body.valid_encoding?
      assert_equal "H\ncaf,1\n", response.body
    end
  end

  test 'a drop is sampled down to the top 50 rows by default' do
    upload_big_source

    assert_response :success
    assert_equal "H\n#{(0..49).to_a.join("\n")}", response.body
  end

  test 'the row-limit dropdown re-samples the file cached by the last drop' do
    upload_big_source
    assert_response :success

    post source_sample_path, params: { mode: 'bottom-3' }

    assert_response :success
    assert_equal "H\n197\n198\n199", response.body
  end

  test 'caching a drop leaves no temporary file behind' do
    cache_dir = SafeFile.safepath_to_string(SafePath.new(SourceUnpacker::SPACE))
    before = Dir.glob(File.join(cache_dir, '*.tmp'))

    upload_big_source

    assert_response :success
    assert_equal before, Dir.glob(File.join(cache_dir, '*.tmp'))
  end

  test 'an unrecognised row-limit mode re-samples to the default, never the whole file' do
    upload_big_source

    post source_sample_path, params: { mode: 'all' }

    assert_response :success
    assert_equal "H\n#{(0..49).to_a.join("\n")}", response.body
  end

  test "sampling before anything's been dropped is a 404, not an empty sample" do
    post source_sample_path, params: { mode: 'top-3' }

    assert_response :not_found
    assert_match(/drop it again/, response.body)
  end

  test 'a drop onto an empty mapping drafts one from the column data and resyncs both panes' do
    post preview_path, params: {
      active_tab: 'form', draft_mapping: '1', source: "NHS Number,Surname\n111 111 1111,Doe\n",
      mapping_yaml: "columns: []\n"
    }, headers: TURBO_STREAM_HEADERS

    assert_response :success
    assert_match(/<turbo-stream action="replace" target="mapping_fields">/, response.body)
    assert_match(/<turbo-stream action="update" target="mapping_yaml_pane">/, response.body)
    assert_match 'standard_mapping: nhsnumber', response.body
    assert_match 'value="Surname"', response.body
    assert_match '1111111111', response.body
  end

  test 'a drop over the preview size limit is not drafted' do
    source = "NHS Number\n#{"111 111 1111\n" * (MappingPreview::MAX_SOURCE_BYTES / 13)}"
    post preview_path, params: {
      active_tab: 'form', draft_mapping: '1', source: source, mapping_yaml: "columns: []\n"
    }, headers: TURBO_STREAM_HEADERS

    assert_response :success
    assert_no_match 'standard_mapping: nhsnumber', response.body
    assert_match 'Source is over 1 MB', response.body
  end

  test 'a drop onto an existing mapping leaves it alone' do
    post preview_path, params: {
      active_tab: 'form', draft_mapping: '1', source: "NHS Number,Surname\n111 111 1111,Doe\n",
      mapping: { columns: { '0' => { column: 'NHS Number', mappings: { '0' => { field: 'id' } } } } }
    }, headers: TURBO_STREAM_HEADERS

    assert_response :success
    assert_no_match(/<turbo-stream action="replace" target="mapping_fields">/, response.body)
    assert_no_match 'standard_mapping: nhsnumber', response.body
  end

  test 'a yaml-tab Xml::Table mapping previews, and shows as an XML mapping in the form' do
    yaml = Rails.root.join('examples/04_basic_xml.yml').read

    post preview_path, params: { active_tab: 'yaml', source: Rails.root.join('examples/04_basic_xml.xml').read,
                                 mapping_yaml: yaml }, headers: TURBO_STREAM_HEADERS

    assert_response :success
    assert_match 'Jane Doe', response.body
    assert_match(/<option selected="selected" value="xml">XML</, response.body)
    assert_match 'value="patient"', response.body
  end

  test 'a dropped XML file is sampled by record and drafted as an XML mapping' do
    xml = "<root>#{(1..60).map { |i| "<r><id>#{i}</id></r>" }.join}</root>"
    post source_upload_path, params: { file: Rack::Test::UploadedFile.new(StringIO.new(xml), 'text/xml', original_filename: 'a.xml') }

    assert_response :success
    assert_equal 50, Nokogiri::XML(response.body).root.element_children.size

    post preview_path, params: { active_tab: 'form', draft_mapping: '1', source: response.body,
                                 mapping_yaml: "columns: []\n" }, headers: TURBO_STREAM_HEADERS
    assert_match 'xml_record_xpath: r', response.body
    assert_match '<td class="px-3 py-2 text-slate-800 dark:text-slate-200 cursor-pointer', response.body
  end

  test 'the XML arrays example shows its array: true fields ticked, and previews them as lists' do
    get root_path(example: '05_xml_arrays')

    assert_response :success
    assert_select 'input[type=checkbox][name="mapping[columns][1][mappings][0][array]"][checked]'
    assert_select 'input[type=checkbox][name="mapping[columns][0][mappings][0][array]"]:not([checked])'

    post preview_path, params: { active_tab: 'yaml', source: Rails.root.join('examples/05_xml_arrays.xml').read,
                                 mapping_yaml: Rails.root.join('examples/05_xml_arrays.yml').read }, headers: TURBO_STREAM_HEADERS
    assert_match '<span class="cell-list-item">C222</span><span class="cell-list-item">C333</span>', response.body
  end

  test 'selecting New in the examples dropdown loads a blank canvas' do
    get root_path, params: { example: '' }

    assert_response :success
    assert_select "option[value=''][selected]", 'New'
    assert_select 'textarea#source' do |textareas|
      assert_equal '', textareas.first.text.strip
    end
  end

  test 'an example name outside the shipped examples falls back to New' do
    get root_path, params: { example: '../config/master' }

    assert_response :success
    assert_select "option[value=''][selected]", 'New'
  end

  test 'New is the default on first load, with no example param' do
    get root_path

    assert_response :success
    assert_select "option[value=''][selected]", 'New'
  end

  test 'the mapping UI distinguishes extraction from transformation' do
    get root_path, params: { example: '01_basic_csv' }

    assert_response :success
    assert_select 'title', 'belt'
    assert_select 'h1 img[alt=?]', 'belt'
    assert_select 'summary', 'Column extract options'
    assert_select 'summary', 'Field transform options'
    assert_no_match 'Required (must be present)', response.body
  end

  private

  def upload_big_source
    Tempfile.create(['big_source', '.csv']) do |tmp|
      tmp.write("H\n#{Array.new(200, &:to_s).join("\n")}")
      tmp.flush
      file = Rack::Test::UploadedFile.new(tmp.path, 'text/csv', original_filename: 'big.csv')
      post source_upload_path, params: { file: file }
    end
  end

  test 'a multi-klass preview shows one output tab per klass, keeping the last-picked one selected' do
    post preview_path, params: {
      active_tab: 'form', output_klass: 'Bar', source: "A,B\n1,2\n",
      mapping: {
        mapping_type: 'tabular', header_lines: '1',
        columns: {
          '0' => { column: 'A', klass: 'Foo, Bar', mappings: { '0' => { field: 'a' } } },
          '1' => { column: 'B', klass: 'Bar', mappings: { '0' => { field: 'b' } } }
        }
      }
    }, headers: TURBO_STREAM_HEADERS

    assert_response :success
    assert_match(%r{aria-selected="false"[^>]*>Foo \(1\)</button>}m, response.body)
    assert_match(%r{aria-selected="true"[^>]*>Bar \(1\)</button>}m, response.body)
  end

  test 'the XML list of records example shows the part each column gives, and previews the records as a table' do
    get root_path(example: '06_xml_list_of_records')

    assert_response :success
    assert_select 'input[name="mapping[columns][1][mappings][0][array_part]"][value=role]'
    assert_select 'input[name="mapping[columns][2][mappings][0][array_part]"][value=name]'

    post preview_path, params: { active_tab: 'yaml', source: Rails.root.join('examples/06_xml_list_of_records.xml').read,
                                 mapping_yaml: Rails.root.join('examples/06_xml_list_of_records.yml').read }, headers: TURBO_STREAM_HEADERS
    assert_match '<tr><td>writer</td><td>Cat</td></tr><tr><td><span class="cell-null">null</span></td><td>Dan</td></tr>', response.body
  end

  test 'the form tab keeps each column\'s part, and previews the records as a table' do
    columns = { '0' => { column: 'Title', mappings: { '0' => { field: 'title' } } },
                '1' => { column: 'Author', xml_attribute: 'role',
                         mappings: { '0' => { field: 'author', array: '1', array_part: 'role' } } },
                '2' => { column: 'Author', mappings: { '0' => { field: 'author', array: '1', array_part: 'name' } } },
                '3' => { column: 'Id', xml_relative_path: 'Category',
                         mappings: { '0' => { field: 'category', array: '1', array_part: 'id' } } },
                '4' => { column: 'Name', xml_relative_path: 'Category',
                         mappings: { '0' => { field: 'category', array: '1', array_part: 'name' } } } }

    post preview_path, params: { active_tab: 'form', source: Rails.root.join('examples/06_xml_list_of_records.xml').read,
                                 mapping: { mapping_type: 'xml', klass: 'Book', xml_record_xpath: 'Book', columns: columns },
                                 mapping_yaml: '' }, headers: TURBO_STREAM_HEADERS

    assert_match '<tr><td>writer</td><td>Cat</td></tr><tr><td><span class="cell-null">null</span></td><td>Dan</td></tr>', response.body
    assert_match '<tr><td>1</td><td>Fiction</td></tr><tr><td>3</td><td>Science Fiction</td></tr>', response.body
    assert_match 'part: role', response.body
  end

  test 'the row identifier example shows its row_identifier and sections in the form' do
    get root_path(example: '07_xml_row_identifier')

    assert_select 'select[name="mapping[row_identifier]"] option[selected][value=uuid]'
    assert_select 'input[name="mapping[columns][1][xml_klass_section]"][value=Chapter]'
  end

  test 'the form tab sets row_identifier, a klass section and a virtual column' do
    columns = { '0' => { column: ':xmlns', klass: 'Book', mappings: { '0' => { field: 'namespace' } } },
                '1' => { column: 'Title', klass: 'Book', mappings: { '0' => { field: 'title' } } },
                '2' => { column: 'Number', klass: 'Chapter', xml_relative_path: 'Chapter', xml_klass_section: 'Chapter',
                         mappings: { '0' => { field: 'number' } } },
                '3' => { column: 'Heading', klass: 'Chapter', xml_relative_path: 'Chapter', xml_klass_section: 'Chapter',
                         mappings: { '0' => { field: 'heading' } } } }

    post preview_path, params: { active_tab: 'form', source: Rails.root.join('examples/07_xml_row_identifier.xml').read,
                                 mapping: { mapping_type: 'xml', xml_record_xpath: 'Book', row_identifier: 'uuid',
                                            columns: columns },
                                 mapping_yaml: '' }, headers: TURBO_STREAM_HEADERS

    assert_match 'row_identifier: uuid', response.body
    assert_match 'column: :xmlns', response.body
    assert_match 'klass_section: Chapter', response.body
    assert_match(/\h{8}-\h{4}-7\h{3}-/, response.body)
  end
end
