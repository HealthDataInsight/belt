# Proposes a first-draft tabular mapping from the column data itself, for a freshly dropped
# source file that has no mapping yet (MappingsController#preview, when the source-dropzone
# controller flags the request). Every header column is listed -- ndr_import validates the
# header row against the mapping's column names, so they all have to be there -- but a column
# only gets a field mapping when at least THRESHOLD of its non-blank cells pass one of the
# DETECTORS below. Anything less confident is left unmapped rather than guessed at.
#
# ponytail: header is always line 1 and detectors are the handful of formats ndr_support already
# cleans/validates; add header-row detection or more detectors when real drops need them.
class MappingDraft
  THRESHOLD = 0.98

  # ndr_import `format:` name => the Date.strptime pattern that recognises it.
  DATE_FORMATS = {
    "dd/mm/yyyy" => "%d/%m/%Y", "yyyymmdd" => "%Y%m%d", "yyyy-mm-dd" => "%Y-%m-%d",
    "dd-mm-yyyy" => "%d-%m-%Y", "dd.mm.yyyy" => "%d.%m.%Y"
  }.freeze

  # Ordered: a column matching several detectors takes the first, so the specific formats
  # (10-digit checksummed NHS numbers) come before the looser ones (dates, sex codes). Each
  # detector pairs a per-value test with the field-mapping options it earns; the field name
  # itself always comes from the column header (see .propose).
  DETECTORS = [
    [ ->(v) { nhs_number?(v.clean(:nhsnumber)) }, { "clean" => :nhsnumber } ],
    [ ->(v) { String::POSTCODE_REGEXP.match?(v.squash) }, { "clean" => :postcode } ],
    # Letters only: a column of bare 1s and 2s is just as likely any other small coded value.
    [ ->(v) { v.match?(/\A(m|f|male|female)\z/i) }, { "clean" => :sex } ],
    *DATE_FORMATS.map { |name, pattern| [ ->(v) { date?(v, pattern) }, { "format" => name } ] }
  ].freeze

  def self.call(source:, delimiter: ",")
    header, *rows = CSV.parse(source.to_s, col_sep: delimiter.presence || ",")
    # ponytail: fewer than two columns is more likely free text than a table; add a
    # column-count consistency check if real single-column CSVs need drafting.
    return nil if header.nil? || header.size < 2

    columns = header.each_with_index.map do |name, index|
      column = { "column" => name.to_s }
      mapping = propose(name.to_s, rows.filter_map { |row| row[index].presence })
      column["mappings"] = [ mapping ] if mapping
      column
    end
    { "header_lines" => 1, "columns" => columns }
  rescue CSV::MalformedCSVError
    nil
  end

  def self.propose(header, values)
    return nil if values.empty?

    DETECTORS.each do |detect, options|
      return { "field" => field_name(header) }.merge(options) if values.count { |v| detect.call(v) } > values.size * THRESHOLD
    end
    nil
  end

  # "NHS Number" => "nhs_number", "Date of Birth" => "date_of_birth".
  def self.field_name(header)
    header.parameterize(separator: "_")
  end

  # Standard NHS number modulus-11 check digit, on the already-cleaned 10-digit string.
  def self.nhs_number?(digits)
    return false unless digits.match?(/\A\d{10}\z/)

    check = (11 - digits[0..8].chars.each_with_index.sum { |d, i| d.to_i * (10 - i) } % 11) % 11
    check != 10 && check == digits[9].to_i
  end

  def self.date?(value, pattern)
    Date.strptime(value, pattern)
    true
  rescue ArgumentError
    false
  end
end
