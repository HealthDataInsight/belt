# Slices a bounded sample of rows out of a (possibly huge) source text -- keeps the first line
# as a header regardless of mode (most tabular mappings expect one; harmless context otherwise),
# then the requested top/bottom/random N of the rest. An XML source is sampled by record instead
# (the root's child elements), so the sample is still a whole document. Used by MappingsController#source_upload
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

  # Starts with markup (after any byte-order mark and whitespace), so is read as XML.
  def self.xml?(text) = text.to_s.match?(/\A﻿?\s*</)

  def initialize(text:, mode:)
    @text = text.to_s
    # Fail closed: an unrecognised mode gets the default bounded sample, never the whole source.
    @match = MODE.match(mode.to_s) || MODE.match(MappingsController::DEFAULT_SAMPLE_MODE)
  end

  def call
    kind = @match[1]
    count = @match[2].to_i
    return xml_sample(kind, count) if self.class.xml?(@text)

    # Rejoin with the source's own terminator (CRLF, CR-only or LF), so it round-trips faithfully.
    newline = @text[NEWLINE] || "\n"
    # split drops a trailing empty string (Ruby, unlike JS, doesn't keep one from a trailing
    # separator) -- chomp first and reattach after, so a source ending in a newline still does.
    trailing_newline = @text.end_with?("\r", "\n")
    header, *body = @text.chomp.split(NEWLINE)

    result = [header, *pick(body, kind, count)].join(newline)
    result = "#{result}#{newline}" if trailing_newline
    cap(result)
  end

  private

  def pick(items, kind, count)
    case kind
    when 'top' then items.first(count)
    when 'bottom' then items.last(count)
    else random_sample(items, count)
    end
  end

  def random_sample(body, count)
    (0...body.size).to_a.sample(count).sort.map { |i| body[i] }
  end

  # The root element with only the sampled records left in it (and none of the whitespace between
  # the rest). Default parse options: recovers from bad markup, never loads DTDs or entities.
  # ponytail: parses the whole drop into memory; stream it with Nokogiri::XML::Reader if big XML drops are slow.
  def xml_sample(kind, count)
    doc = Nokogiri::XML(@text)
    return cap(@text) unless doc.root

    records = doc.root.element_children.to_a
    doc.root.children.unlink
    pick(records, kind, count).each { |record| doc.root.add_child(record) }
    cap(doc.to_xml)
  end

  # scrub drops a multibyte character the byte cut splits in two
  def cap(result)
    result.bytesize > MAX_BYTES ? result.byteslice(0, MAX_BYTES).scrub('') : result
  end
end
