# View helpers for the mapping editor: preview cells, example names and capture highlights.
module MappingsHelper
  # ndr_import maps dates/times to Date/DateTime/Time objects; render them
  # as plain dates rather than full ISO timestamps.
  # An array field's list shows as its items, and a list of records as a table of its own: a row per
  # record, a column per part, null where a record lacks one (styled in show.html.erb).
  def format_cell(value)
    return records_table(value) if value.is_a?(Array) && value.first.is_a?(Hash)
    return safe_join(value.map { content_tag(:span, format_cell(_1), class: 'cell-list-item') }) if value.is_a?(Array)
    return value.strftime('%Y-%m-%d') if value.respond_to?(:strftime)

    value.to_s
  end

  def records_table(records)
    parts = records.flat_map(&:keys).uniq
    content_tag(:table, class: 'cell-records') do
      content_tag(:thead, content_tag(:tr, safe_join(parts.map { content_tag(:th, _1) }))) +
        content_tag(:tbody, safe_join(records.map do |record|
          content_tag(:tr, safe_join(parts.map { |part| content_tag(:td, record_part(record[part])) }))
        end))
    end
  end

  def record_part(value) = value.nil? ? content_tag(:span, 'null', class: 'cell-null') : format_cell(value)

  # "01_basic_csv" -> "basic_csv", for the examples dropdown.
  def example_label(name)
    name.sub(/\A\d+_/, '')
  end

  # Splits one source line into an ordered run of segments covering its full length, each
  # tagged with whichever of `ranges` (MappingPreview::Highlight-shaped: #start, #finish,
  # #column, #row_index, #klasses, already filtered to this line) cover it -- a boundary sweep, so a run
  # under more than one overlapping capture carries every tag it belongs to rather than picking
  # just one. Pure rendering logic; ndr_import has no reason to expose this itself.
  def highlight_segments(text, ranges)
    return [{ text: text, tags: [] }] if ranges.blank?

    boundaries = ([0, text.length] + ranges.flat_map { |range| [range.start, range.finish] }).uniq.sort
    boundaries.each_cons(2).map do |from, to|
      tags = ranges.select { |range| range.start <= from && range.finish >= to }.
             map { |range| { column: range.column, row: range.row_index, klasses: range.klasses }.compact }
      { text: text[from...to], tags: tags }
    end
  end

  # Renders one source line as highlight-ready markup: a plain text node for any segment
  # captured by nothing, a <mark> (dim at rest -- see source_highlight_controller.js, which
  # switches individual marks to full-strength) carrying its tags as JSON for any segment
  # captured by one or more columns.
  def highlighted_line(text, ranges)
    safe_join(highlight_segments(text, ranges).map do |segment|
      next segment[:text] if segment[:tags].empty?

      content_tag(:mark, segment[:text],
                  class: 'captured-mark',
                  data: { source_highlight_target: 'mark', tags: segment[:tags].to_json })
    end)
  end
end
