require 'test_helper'

class MappingsHelperTest < ActionView::TestCase
  Highlight = MappingPreview::Highlight

  test 'highlight_segments returns the whole line untagged when nothing captured it' do
    segments = highlight_segments('hello world', [])

    assert_equal [{ text: 'hello world', tags: [] }], segments
  end

  test 'highlight_segments splits overlapping ranges into runs tagged with every column that covers them' do
    # "hello world" -- "hello" (0...5) captured by column A, "llo wo" (2...8) captured by column B.
    ranges = [
      Highlight.new(column: 'a', row_index: 0, start: 0, finish: 5),
      Highlight.new(column: 'b', row_index: 0, start: 2, finish: 8)
    ]

    segments = highlight_segments('hello world', ranges)

    assert_equal [
      { text: 'he', tags: [{ column: 'a', row: 0 }] },
      { text: 'llo', tags: [{ column: 'a', row: 0 }, { column: 'b', row: 0 }] },
      { text: ' wo', tags: [{ column: 'b', row: 0 }] },
      { text: 'rld', tags: [] }
    ], segments
  end

  test 'highlighted_line escapes captured and plain text alike' do
    ranges = [Highlight.new(column: 'a', row_index: 0, start: 0, finish: 9)]

    html = highlighted_line('<script>alert(1)</script>', ranges)

    assert_not_includes html, '<script>'
    assert_includes html, '&lt;script&gt;'
  end

  test 'format_cell shows a list as its items, each formatted and escaped' do
    html = format_cell([Date.new(2024, 2, 1), '<b>'])

    assert_equal '<span class="cell-list-item">2024-02-01</span><span class="cell-list-item">&lt;b&gt;</span>', html
  end

  test 'format_cell shows a list of records as a table, a row per record, null where a part is missing' do
    html = format_cell([{ 'role' => 'writer', 'name' => 'Ann' }, { 'role' => nil, 'name' => '<b>' }])

    assert_equal '<table class="cell-records"><thead><tr><th>role</th><th>name</th></tr></thead><tbody>' \
                 '<tr><td>writer</td><td>Ann</td></tr>' \
                 '<tr><td><span class="cell-null">null</span></td><td>&lt;b&gt;</td></tr></tbody></table>', html
  end
end
