# Slices a bounded sample of rows out of a (possibly huge) source text -- keeps the first line
# as a header regardless of mode (most tabular mappings expect one; harmless context otherwise),
# then the requested top/bottom/random N of the rest. Used by MappingsController#source_upload
# and #source_sample so a dropped 100MB CSV is never round-tripped to the browser whole.
class SourceSampler
  # Digits capped so the count fits a C long (Array#first/last/sample raise RangeError beyond
  # one) and a huge digit run isn't converted; a longer count falls back to the default sample.
  MODE = /\A(top|bottom|random)-(\d{1,9})\z/
  NEWLINE = /\r\n|\r|\n/
  # Row counts bound lines, not bytes -- a single-line blob or one with huge records would
  # otherwise still come back whole, so the result is cut off at this size too.
  MAX_BYTES = 1.megabyte

  def self.call(text:, mode:)
    new(text: text, mode: mode).call
  end

  def initialize(text:, mode:)
    @text = text.to_s
    # Fail closed: an unrecognised mode gets the default bounded sample, never the whole source.
    @match = MODE.match(mode.to_s) || MODE.match(MappingsController::DEFAULT_SAMPLE_MODE)
  end

  def call
    kind = @match[1]
    count = @match[2].to_i
    # Rejoin with the source's own terminator (CRLF, CR-only or LF), so it round-trips faithfully.
    newline = @text[NEWLINE] || "\n"
    # split drops a trailing empty string (Ruby, unlike JS, doesn't keep one from a trailing
    # separator) -- chomp first and reattach after, so a source ending in a newline still does.
    trailing_newline = @text.end_with?("\r", "\n")
    header, *body = @text.chomp.split(NEWLINE)

    sample =
      case kind
      when 'top' then body.first(count)
      when 'bottom' then body.last(count)
      else random_sample(body, count)
      end

    result = [header, *sample].join(newline)
    result = "#{result}#{newline}" if trailing_newline
    # scrub drops a multibyte character the byte cut splits in two
    result.bytesize > MAX_BYTES ? result.byteslice(0, MAX_BYTES).scrub('') : result
  end

  private

  def random_sample(body, count)
    (0...body.size).to_a.sample(count).sort.map { |i| body[i] }
  end
end
