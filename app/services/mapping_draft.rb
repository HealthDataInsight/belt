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
    'dd/mm/yyyy' => '%d/%m/%Y', 'yyyymmdd' => '%Y%m%d', 'yyyy-mm-dd' => '%Y-%m-%d',
    'dd-mm-yyyy' => '%d-%m-%Y', 'dd.mm.yyyy' => '%d.%m.%Y'
  }.freeze

  # Ordered: a column matching several detectors takes the first, so the specific formats
  # (10-digit checksummed NHS numbers) come before the looser ones (dates, sex codes). Each
  # detector pairs a per-value test with the column options it earns: the demographic ones use
  # the app's `standard_mapping:` shorthand (config/mappings/standard_mappings.yml), which
  # carries the field name and cleaning; dates get an inline field named after the header.
  DETECTORS = [
    [->(v) { nhs_number?(v.clean(:nhsnumber)) }, ->(_header) { { 'standard_mapping' => 'nhsnumber' } }],
    [->(v) { String::POSTCODE_REGEXP.match?(v.squash) }, ->(_header) { { 'standard_mapping' => 'postcode' } }],
    # Letters only: a column of bare 1s and 2s is just as likely any other small coded value.
    [->(v) { v.match?(/\A(m|f|male|female)\z/i) }, ->(_header) { { 'standard_mapping' => 'sex' } }],
    *DATE_FORMATS.map do |name, pattern|
      [->(v) { date?(v, pattern) }, lambda { |header|
        { 'mappings' => [{ 'field' => field_name(header), 'format' => name }] }
      }]
    end
  ].freeze

  def self.call(source:, delimiter: ',')
    return draft_xml(source) if SourceSampler.xml?(source)

    header, *rows = CSV.parse(source.to_s, col_sep: delimiter.presence || ',')
    # ponytail: fewer than two columns is more likely free text than a table; add a
    # column-count consistency check if real single-column CSVs need drafting.
    return nil if header.nil? || header.size < 2

    columns = header.each_with_index.map do |name, index|
      { 'column' => name.to_s }.merge(propose(name.to_s, rows.filter_map { |row| row[index].presence }))
    end
    { 'header_lines' => 1, 'columns' => columns }
  rescue CSV::MalformedCSVError
    nil
  end

  # Records are the root's first kind of child element. ndr_import wants every populated leaf of a
  # record mapped, so each one found in any record gets a column -- named, and found, the way
  # NdrImport::Xml::Table itself names and finds them -- and a field: a detected one, or one named
  # after its path.
  def self.draft_xml(source)
    records = Nokogiri::XML(source).root&.element_children.to_a
    return nil if records.empty?

    records = records.select { |record| record.name == records.first.name }
    gem_table = NdrImport::Xml::Table.new('klass' => 'Record', 'columns' => [])
    xpaths = records.flat_map { |record| gem_table.send(:mappable_xpaths_from, record) }
    { 'xml_record_xpath' => records.first.name, 'columns' => xml_columns(gem_table, records, xpaths) }
  end

  # [2]-style indices mark a repeated element; ndr_import maps each repeat by its unindexed column.
  # A repeated element with more than one part (attributes, text) is a list of records, its field
  # named after the element and each part after its attribute, or "text".
  def self.xml_columns(gem_table, records, xpaths)
    repeats = xpaths.select { repeat?(_1) }.map { unindexed(_1) }
    unique = xpaths.map { unindexed(_1) }.uniq
    parted = unique.group_by { element_of(_1) }.select { |_, group| group.many? && repeats.intersect?(group) }
    unique.map do |xpath|
      column = xml_column(gem_table, records, xpath, array: repeats.include?(xpath))
      parted.key?(element_of(xpath)) ? as_part(column, element_of(xpath), xpath) : column
    end
  end

  def self.element_of(xpath) = xpath.sub(%r{/@[^/]+\z}, '')

  def self.as_part(column, element, xpath)
    part = xpath[%r{/@([^/]+)\z}, 1] || 'text'
    field = field_name(element.tr('/', ' '))
    mappings = column['mappings'].map { _1.merge('field' => field, 'array' => { 'part' => part }) }
    column.merge('mappings' => mappings)
  end

  def self.unindexed(xpath) = xpath.gsub(/\[\d+\]/, '')

  # An element (not just a section around it) numbered in a record repeats: it's drafted as a list.
  def self.repeat?(xpath) = xpath.sub(%r{/@[^/]+\z}, '').match?(/\[\d+\]\z/)

  def self.xml_column(gem_table, records, xpath, array: false)
    parts = gem_table.send(:labelled_xpath_components_from, xpath.dup)
    cell = { 'relative_path' => parts[:column_relative_path], 'attribute' => parts[:column_attribute] }.compact
    field = field_name(xpath.delete('@').tr('/', ' '))
    values = records.filter_map { |record| record.at_xpath(xpath)&.text.presence }
    options = propose(field, values).presence || { 'mappings' => [{ 'field' => field }] }
    options = listed(options, field) if array
    { 'column' => parts[:column_name], 'xml_cell' => cell.presence }.compact.merge(options)
  end

  # Every field mapping array: true.
  # ponytail: a list drops a detected standard mapping (its field mappings live in the registry,
  # where array: can't be set); add `array:` to standard mappings if repeated ones need cleaning.
  def self.listed(options, field)
    mappings = Array(options['mappings']).presence || [{ 'field' => field }]
    { 'mappings' => mappings.map { |mapping| mapping.merge('array' => true) } }
  end

  def self.propose(header, values)
    return {} if values.empty?

    DETECTORS.each do |detect, options|
      return options.call(header) if values.count { |v| detect.call(v) } > values.size * THRESHOLD
    end
    {}
  end

  # "NHS Number" => "nhs_number", "Date of Birth" => "date_of_birth".
  def self.field_name(header)
    header.parameterize(separator: '_')
  end

  # Standard NHS number modulus-11 check digit, on the already-cleaned 10-digit string.
  def self.nhs_number?(digits)
    return false unless digits.match?(/\A\d{10}\z/)

    check = (11 - (digits[0..8].chars.each_with_index.sum { |d, i| d.to_i * (10 - i) } % 11)) % 11
    check != 10 && check == digits[9].to_i
  end

  def self.date?(value, pattern)
    Date.strptime(value, pattern)
    true
  rescue ArgumentError
    false
  end
end
