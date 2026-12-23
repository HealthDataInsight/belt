# Where each XML column's value sits in the source text, as MappingPreview::Highlights for the
# Captured pane. Which element or attribute each column read is recorded from ndr_import itself
# (XmlNodeTracking, in config/initializers/ndr_import_capture_tracking.rb), so this never decides
# that for itself. Where that node sits in the text is another matter: neither ndr_import nor
# libxml keeps source offsets, so the source's start tags are scanned in order and paired with
# the parsed document's elements, checked name by name -- any mismatch (markup the scan misreads)
# means no highlights at all rather than wrong ones.
#
# Each highlight is tagged with a field its column fills (what an output cell is clicked by), so
# a column feeding a joined field (surname + forename -> full_name) lights up under that field.
#
# The scan works on the source's bytes (a match's character offset costs a pass over everything
# before it); only each highlight's own line is converted back to the character offsets the
# Captured pane uses.
class XmlHighlights
  # Comments, CDATA, processing instructions and the doctype are skipped; a start tag's name is captured.
  TAG = %r{<!--.*?-->|<!\[CDATA\[.*?\]\]>|<\?.*?\?>|<!DOCTYPE[^>\[]*(?:\[.*?\])?\s*>|<([^\s/>!?][^\s/>]*)}m
  # The rest of a start tag after its name: its attributes, then > (group 1: / if it self-closes).
  START_TAG_REST = %r{\G(?:\s+[^\s=/>]+\s*=\s*(?:"[^"]*"|'[^']*'))*\s*(/?)>}
  ATTRIBUTE = /\s+([^\s=>]+)\s*=\s*(?:"([^"]*)"|'([^']*)')/

  def self.call(...) = new(...).call

  # +read+ is XmlNodeTracking's record: per source record, [column, node it read] pairs.
  def initialize(source, read, table)
    @bytes = source.b
    @read = read.to_a
    @table = table
    @document = @read.flat_map { |columns| columns.map(&:last) }.compact.first&.document
  end

  def call
    return [] if @document.nil? || offsets.nil?

    @read.each_with_index.flat_map do |columns, row_index|
      columns.flat_map do |column, node|
        node ? highlights(node, *fields_and_klasses(column), row_index) : []
      end
    end
  end

  private

  def highlights(node, fields, klasses, row_index)
    from, to = value_range(node)
    return [] unless from

    line_segments(from, to).flat_map do |line_number, start, finish|
      fields.map do |field|
        MappingPreview::Highlight.new(row_index: row_index, column: field, klasses: klasses,
                                      line_number: line_number, start: start, finish: finish)
      end
    end
  end

  # The fields a column fills (standard mapping merged in, as ndr_import's own masked mappings do),
  # none when it isn't captured, and its klasses.
  def fields_and_klasses(column)
    column = @table.send(:standard_mapping, column['standard_mapping'], column) if column['standard_mapping']
    fields = column['do_not_capture'] ? [] : Array(column['mappings']).map { |mapping| mapping['field'].to_s }.uniq
    [fields, column['klass'] && Array(column['klass']).flatten]
  end

  # The value's [start, end) byte range: an element's text (trimmed), or an attribute's value.
  def value_range(node)
    element = node.is_a?(Nokogiri::XML::Attr) ? node.parent : node
    at = offsets[element.pointer_id]
    tag = at && START_TAG_REST.match(@bytes, at + 1 + qualified_name(element).bytesize)
    return unless tag

    if node.is_a?(Nokogiri::XML::Attr)
      attribute_range(node, at, tag.end(0))
    elsif tag[1].empty?
      trimmed(tag.end(0), @bytes.index('<', tag.end(0)) || @bytes.bytesize)
    end
  end

  def attribute_range(attribute, tag_start, tag_end)
    name = qualified_name(attribute)
    @bytes.byteslice(tag_start...tag_end).scan(ATTRIBUTE) do
      match = Regexp.last_match
      next unless match[1] == name

      group = match[2] ? 2 : 3
      return [tag_start + match.begin(group), tag_start + match.end(group)]
    end
    nil
  end

  # ponytail: a value broken up by a comment or CDATA is only highlighted up to it.
  def trimmed(from, to)
    text = @bytes.byteslice(from...to)
    from += text.bytesize - text.lstrip.bytesize
    to -= text.bytesize - text.rstrip.bytesize
    [from, to] if to > from
  end

  # Each element's start-tag offset, by pointer_id; nil when the scan and the parse disagree.
  def offsets
    return @offsets if defined?(@offsets)

    starts = []
    @bytes.scan(TAG) { starts << [Regexp.last_match(1), Regexp.last_match.begin(0)] if Regexp.last_match(1) }
    elements = @document.xpath('//*').to_a
    pairs = elements.zip(starts)
    agree = elements.size == starts.size && pairs.all? { |element, (name, _)| qualified_name(element) == name }
    @offsets = (pairs.to_h { |element, (_, at)| [element.pointer_id, at] } if agree)
  end

  # In bytes, to compare with the scan.
  def qualified_name(node)
    prefix = node.namespace&.prefix
    (prefix ? "#{prefix}:#{node.name}" : node.name).b
  end

  # [line number, start, finish] in characters, within each source line (split on "\n", as the
  # Captured pane is) the byte range covers.
  def line_segments(from, to)
    first = lines.bsearch_index { |(_, line_end)| line_end >= from } || lines.size
    (first...lines.size).lazy.take_while { |number| lines[number][0] < to }.filter_map do |number|
      line_start, line_end = lines[number]
      start = [from, line_start].max
      finish = [to, line_end].min
      [number, chars(line_start, start), chars(line_start, finish)] if finish > start
    end.to_a
  end

  def chars(line_start, offset)
    @bytes.byteslice(line_start, offset - line_start).force_encoding(Encoding::UTF_8).length
  end

  # Each line's [start, end) byte range, up to its "\n" (or the end of the source).
  def lines
    @lines ||= begin
      line_start = 0
      @bytes.each_line.map do |line|
        range = [line_start, line_start + line.delete_suffix("\n").bytesize] # keeps a "\r", as the pane does
        line_start += line.bytesize
        range
      end
    end
  end
end
