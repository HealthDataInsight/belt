# Ticket #6 needs to highlight, in the raw source text, exactly which characters each
# non-tabular column's `capture` pattern matched -- without reimplementing any of ndr_import's
# own matching logic. These three prepended modules are purely additive (same shape as the
# gem's own existing Line#captured_fields/captures_values): each calls `super` for the real,
# unmodified gem behaviour first, and only *records* extra detail about what the gem already
# computed.
#
# `ColumnMapping#capture_value` matches with plain `String#match`, so a greedy pattern (e.g.
# `/.*code:(\d+)/`) can make Ruby's regex engine pick the *last* of several occurrences on a
# line, not the first -- searching for the captured value in the line after the fact (e.g.
# `String#index`) would silently highlight the wrong occurrence whenever that text also appears
# earlier. So instead this re-walks the same pattern(s) against the same text to recover the
# match offsets, then verifies the resulting substring against the gem's real return value
# before recording it -- any mismatch means the offset is dropped rather than risking a wrong
# highlight.
module NdrImportCaptureTracking
  module RangeTracking
    attr_accessor :capture_ranges

    def initialize(*)
      super
      @capture_ranges = []
    end
  end

  module OffsetTracking
    def capture_value(line)
      value = super
      record_capture_range(line, value) if value
      value
    end

    private

    # Mirrors the pattern-chaining loop in NdrImport::NonTabular::ColumnMapping#capture_value
    # (each subsequent pattern, if any, matches against the group captured by the previous one)
    # purely to recover *offsets* -- the actual matching is the exact same patterns against the
    # exact same text, so whichever occurrence Ruby's regex engine picks is what gets recorded.
    def record_capture_range(line, value)
      text = line.to_s
      patterns = [ @cell_mapping["capture"] ].flatten
      absolute_start, current = patterns.reduce([ 0, text ]) do |(offset, remaining), pattern|
        matchdata = remaining.match(pattern)
        break unless matchdata

        [ offset + matchdata.begin(1), matchdata[1] ]
      end
      return unless absolute_start

      leading_whitespace = current.length - current.lstrip.length
      start = absolute_start + leading_whitespace
      finish = start + value.length
      return unless text[start...finish] == value

      line.capture_ranges << { column: @name, start: start, finish: finish }
    end
  end

  # An XML record's values are each column's xpath read off the record element, so the source
  # *element* behind each value is known to the gem, if not where it sits in the source text
  # (XmlHighlights works that out). This records, per record, each column -- including the ones
  # the gem adds for repeated elements -- with the one element or attribute it read, or nil when
  # it read nothing (the gem takes no match, or more than one, as blank).
  module XmlNodeTracking
    def xml_line_from(line)
      values = super
      Thread.current[:ndr_import_xml_nodes]&.push(
        @augmented_columns.zip(@augmented_column_xpaths).map do |column, xpath|
          nodes = line.xpath(xpath)
          [column, nodes.one? ? nodes.first : nil]
        end
      )
      values
    end
  end

  module RecordTracking
    def tabulate(mappings)
      result = super
      Thread.current[:ndr_import_capture_records]&.push(self)
      result
    end
  end
end

Rails.application.config.to_prepare do
  NdrImport::NonTabular::Line.prepend(NdrImportCaptureTracking::RangeTracking)
  NdrImport::NonTabular::ColumnMapping.prepend(NdrImportCaptureTracking::OffsetTracking)
  NdrImport::NonTabular::Record.prepend(NdrImportCaptureTracking::RecordTracking)
  NdrImport::Xml::Table.prepend(NdrImportCaptureTracking::XmlNodeTracking)
end
