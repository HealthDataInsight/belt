# Slices a bounded sample of rows out of a (possibly huge) source text -- keeps the first line
# as a header regardless of mode (most tabular mappings expect one; harmless context otherwise),
# then the requested top/bottom/random N of the rest. Used by MappingsController#source_upload
# and #source_sample so a dropped 100MB CSV is never round-tripped to the browser whole.
class SourceSampler
  MODE = /\A(top|bottom|random)-(\d+)\z/

  def self.call(text:, mode:)
    new(text: text, mode: mode).call
  end

  def initialize(text:, mode:)
    @text = text.to_s
    @match = MODE.match(mode.to_s)
  end

  def call
    return @text unless @match

    kind = @match[1]
    # split drops a trailing empty string (Ruby, unlike JS, doesn't keep one from a trailing
    # separator) -- chomp first and reattach after, so a source ending in a newline still does.
    trailing_newline = @text.end_with?("\n")
    header, *body = @text.chomp.split("\n")
    # Array#first/last/sample raise RangeError on counts beyond a C long, so clamp first.
    count = @match[2].to_i.clamp(0, body.size)

    sample =
      case kind
      when 'top' then body.first(count)
      when 'bottom' then body.last(count)
      else random_sample(body, count)
      end

    result = [header, *sample].join("\n")
    trailing_newline ? "#{result}\n" : result
  end

  private

  def random_sample(body, count)
    (0...body.size).to_a.sample(count).sort.map { |i| body[i] }
  end
end
