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
Rails.application.config.to_prepare do
  module NdrImportCaptureRangeTracking
    attr_accessor :capture_ranges

    def initialize(*)
      super
      @capture_ranges = []
    end
  end

  module NdrImportCaptureOffsetTracking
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
      current = text
      absolute_start = 0

      [@cell_mapping['capture']].flatten.each do |pattern|
        matchdata = current.match(pattern)
        return unless matchdata

        absolute_start += matchdata.begin(1)
        current = matchdata[1]
      end

      leading_whitespace = current.length - current.lstrip.length
      start = absolute_start + leading_whitespace
      finish = start + value.length
      return unless text[start...finish] == value

      line.capture_ranges << { column: @name, start: start, finish: finish }
    end
  end

  module NdrImportCaptureRecordTracking
    def tabulate(mappings)
      result = super
      Thread.current[:ndr_import_capture_records]&.push(self)
      result
    end
  end

  NdrImport::NonTabular::Line.prepend(NdrImportCaptureRangeTracking)
  NdrImport::NonTabular::ColumnMapping.prepend(NdrImportCaptureOffsetTracking)
  NdrImport::NonTabular::Record.prepend(NdrImportCaptureRecordTracking)
end
