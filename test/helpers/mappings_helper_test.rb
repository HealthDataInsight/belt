require 'test_helper'

class MappingsHelperTest < ActionView::TestCase
  Highlight = MappingPreview::Highlight

  test 'map_to_text writes one line per pair and shows a scalar map as-is' do
    assert_equal "M -> Male\nF -> Female", map_to_text('M' => 'Male', 'F' => 'Female')
    assert_equal 'M -> Male', map_to_text('M -> Male')
    assert_equal '5', map_to_text(5)
  end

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
end
