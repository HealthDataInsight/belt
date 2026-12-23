# Translates between this app's flat form-param mapping hash (the shape the form
# fields in app/views/mappings read/write) and the hash shape a real ndr_import
# mapping file uses (the shape NdrImport::Table/NdrImport::NonTabular::Table expect).
#
# Which direction a hash is in is told apart by "mapping_type" (form shape, an
# explicit field the form's <select> sets) vs. the presence of "start_line_pattern"
# (ndr_import shape — the one field the gem itself requires for non-tabular
# mappings, so it doubles as the discriminator without adding an app-only key to
# the exported YAML).
class NdrImportMapping
  extend FormPatching
  extend XmlForm

  DEFAULT_KLASS = 'Record'.freeze
  DEFAULT_HEADER_LINES = 1
  NON_TABULAR_TABLE_OPTIONS = %w[start_line_pattern end_line_pattern start_in_a_record end_in_a_record].freeze

  # Builds the real NdrImport::Table (or FixedWidth::Table/NonTabular::Table/Xml::Table) a normalized
  # mapping describes, so both MappingPreview (browser) and import:run (CLI) run data
  # through the exact same table -- told apart the same way .to_form_hash/.fixed_width? are.
  # +source_options+ are any other Table options (filename_pattern, delimiter, ...), which
  # import:run needs to pick and read each file and table.
  def self.build_table(mapping, source_options = {})
    columns = Array(mapping['columns'])
    raise 'Add at least one column with a field to map it to' if columns.blank?

    check_indices(columns)

    options = source_options.merge(mapping.slice('row_identifier'),
                                   'klass' => klass_for(mapping, columns), 'columns' => columns)
    return xml_table(mapping, options) if xml?(mapping)

    footer_lines = mapping['footer_lines'] || 0
    if non_tabular?(mapping)
      NdrImport::NonTabular::Table.new(options.merge(mapping.slice(*NON_TABULAR_TABLE_OPTIONS)))
    elsif fixed_width?(mapping)
      # No header_lines: consume_header_line assumes a pre-split column array, which a raw
      # fixed-width line isn't -- every real fixed-width mapping in the wild uses header_lines: 0.
      NdrImport::FixedWidth::Table.new(options.merge('header_lines' => 0, 'footer_lines' => footer_lines))
    else
      header_lines = mapping['header_lines'] || DEFAULT_HEADER_LINES
      NdrImport::Table.new(options.merge('header_lines' => header_lines, 'footer_lines' => footer_lines))
    end
  end

  # ndr_import uses these as raw Array indices, so a huge one would allocate gigabytes.
  def self.check_indices(columns)
    columns.flat_map { |column| Array(column['mappings']) }.product(%w[order priority zip_order]).each do |map, key|
      value = map[key]
      raise "#{key} must be between 0 and 1000, not #{value}" if value.is_a?(Numeric) && !value.between?(0, 1000)
    end
  end

  # A table-level klass makes ndr_import ignore every column-level one, so only fall back to
  # DEFAULT_KLASS when no column has a klass of its own -- otherwise the gem masks the columns
  # per klass and yields one record per klass (instance, e.g. "Test#1"/"Test#2") per source row.
  # A nil klass is left unset.
  def self.klass_for(mapping, columns) = mapping['klass'] || (DEFAULT_KLASS if columns.none? { |col| col['klass'] })

  # NdrImport::File::Xml only reads a source whose table says format: xml_table.
  def self.xml_table(mapping, options)
    XmlTable.new({ 'format' => 'xml_table' }.merge(options, mapping.slice(*XmlTable::MAPPING_OPTIONS)))
  end

  # Each klass instance's columns, as Import writes them: XmlTable adds its shared klass's to the others.
  # ponytail: Table#masked_mappings is private, but reusing it beats re-deriving its klass masking.
  def self.klass_columns(table) = table.respond_to?(:klass_columns) ? table.klass_columns : table.send(:masked_mappings)

  # An XML mapping says which element is a record; ndr_import needs nothing else to tell it apart.
  def self.xml?(mapping) = mapping.key?('xml_record_xpath')

  def self.non_tabular?(mapping) = mapping.key?('start_line_pattern')

  # Read as delimited text (fixed-width too, which ignores the delimiter); a DELIMITER fallback applies.
  def self.delimited?(mapping) = !non_tabular?(mapping) && !xml?(mapping)

  # A loaded mapping can be a plain Hash, an Array wrapping one (ndr_import mapping files can
  # define more than one table per file; this app only ever uses the first), or a real
  # NdrImport::Table instance (when the YAML used a `!ruby/object:...` tag) -- reduce all three
  # to the same plain "ndr_import shape" Hash the rest of the app deals in.
  def self.normalize(loaded)
    loaded = loaded.first if loaded.is_a?(Array)
    loaded.is_a?(NdrImport::Table) ? hash_from_table(loaded) : loaded
  end

  def self.to_form_hash(mapping)
    if mapping.is_a?(Hash) && mapping.key?('start_line_pattern')
      non_tabular_to_form(mapping)
    else
      tabular_to_form(mapping, fixed_width: mapping.is_a?(Hash) && fixed_width?(mapping))
    end
  end

  # A fixed-width mapping has the exact same top-level shape as a plain tabular one (no field of
  # its own to key off, unlike non-tabular's "start_line_pattern") -- told apart only by whether
  # any of its columns carry an `unpack_pattern`.
  def self.fixed_width?(mapping) = Array(mapping['columns']).any? { |column| column['unpack_pattern'].present? }

  # A loaded example can round-trip as a real NdrImport::Table/NonTabular::Table instance
  # (when its YAML uses a `!ruby/object:...` tag) rather than a plain Hash. Extracts its
  # options into the same plain "ndr_import shape" hash a plain-Hash example already is,
  # mirroring NdrImport::Table#encode_with (the gem's own instance -> Hash serialisation).
  def self.hash_from_table(table)
    table.all_valid_options.each_with_object({}) do |option, hash|
      value = table.send(option)
      hash[option] = value if value
    end
  end

  def self.tabular_to_form(mapping, fixed_width: false)
    {
      # An XML mapping is a tabular one whose rows are the record elements (see .build_table).
      'mapping_type' => ('xml' if xml?(mapping)) || (fixed_width ? 'fixed_width' : 'tabular'),
      'klass' => mapping['klass'],
      'header_lines' => mapping['header_lines'],
      'xml_record_xpath' => mapping['xml_record_xpath'],
      'row_identifier' => mapping['row_identifier']&.to_s,
      'shared_klass' => mapping['shared_klass'],
      'metadata_klass' => mapping['metadata_klass'],
      'columns' => Array(mapping['columns']).map do |column|
        column_to_form(column, non_tabular: false, fixed_width: fixed_width).merge(xml_cell_to_form(column['xml_cell']))
      end
    }
  end

  def self.non_tabular_to_form(mapping)
    {
      'mapping_type' => 'non_tabular',
      'klass' => mapping['klass'],
      'start_line_pattern' => regexp_source(mapping['start_line_pattern']),
      'end_line_pattern' => regexp_source(mapping['end_line_pattern']),
      'start_in_a_record' => mapping['start_in_a_record'],
      'end_in_a_record' => mapping['end_in_a_record'],
      'row_identifier' => mapping['row_identifier']&.to_s,
      'columns' => Array(mapping['columns']).map { |column| column_to_form(column, non_tabular: true) }
    }
  end

  def self.column_to_form(column, non_tabular:, fixed_width: false)
    decode = Array(column['decode']).map(&:to_s)
    form = {
      # A column defined via `standard_mapping:` instead of `column:` has no name of its own —
      # fall back to the standard mapping's name so the field doesn't render blank, mirroring
      # NdrImport::NonTabular::ColumnMapping's own name-fallback chain.
      'column' => column_name_to_form(column['column']) || column['standard_mapping'],
      'standard_mapping' => column['standard_mapping'],
      'klass' => klass_to_form(column['klass']),
      'do_not_capture' => column['do_not_capture'],
      'decode_base64' => decode.include?('base64'),
      'decode_word_doc' => decode.include?('word_doc'),
      'mappings' => Array(column['mappings']).map { |field_mapping| field_mapping_to_form(field_mapping) }
    }
    form.merge!(non_tabular_cell_to_form(column['non_tabular_cell'])) if non_tabular
    form['unpack_pattern'] = column['unpack_pattern'] if fixed_width

    form
  end

  # A virtual column (:filename, :xmlns) is a Symbol, shown as typed in YAML.
  def self.column_name_to_form(name) = name.is_a?(Symbol) ? name.inspect : name

  # Inverse of .column_name_to_form; any other name stays a String.
  def self.column_name(name) = VIRTUAL_COLUMNS.include?(name) ? name.delete_prefix(':').to_sym : name

  VIRTUAL_COLUMNS = %w[:filename :xmlns].freeze

  # %w[Patient Test#1] -> "Patient, Test#1" (inverse of FormPatching#build_klass).
  def self.klass_to_form(klass) = Array(klass).flatten.join(', ').presence

  def self.non_tabular_cell_to_form(cell)
    cell ||= {}
    lines = cell['lines']
    from, to = case lines
               when Range then [lines.begin, lines.end]
               when Integer then [lines, lines]
               end

    {
      'non_tabular_lines_from' => from,
      'non_tabular_lines_to' => to,
      'non_tabular_capture' => regexp_source(cell['capture'])
    }
  end

  # The form fields that show a field mapping's own value as it is.
  FIELD_MAPPING_FORM_KEYS = %w[field format time match daysafter priority order join zip_order split_char array].freeze

  def self.field_mapping_to_form(field_mapping)
    FIELD_MAPPING_FORM_KEYS.index_with { field_mapping[_1] }.merge(
      'clean' => field_mapping['clean']&.to_s,
      'keep_blank_values' => field_mapping['compact'] == false,
      'replace' => replace_to_form(field_mapping['replace']),
      'array_part' => (field_mapping['array']['part'] if field_mapping['array'].is_a?(Hash))
    )
  end

  # The replace rows' match dropdown: value => label.
  REPLACE_MATCHES = {
    'exact_ignore_case' => 'Exact match (case insensitive)',
    'exact' => 'Exact match (cAse seNsiTive)',
    'regexp' => 'Regular Expression'
  }.freeze

  # Characters that make a pattern more than literal text; escaped when the form writes an exact match.
  REPLACE_METACHARACTERS = /[.*?+^$|()\[\]{}\\]/

  # `replace` as the form's rows -- [{ 'from', 'to', 'match' }] -- or nil when it isn't regexp
  # keys to string replacements (e.g. a plain-string pattern, or a scalar), so it stays YAML-only.
  def self.replace_to_form(replace)
    return [] if replace.nil?

    hashes = replace.is_a?(Array) ? replace : [replace]
    return nil unless hashes.all?(Hash)

    rules = hashes.flat_map { |hash| hash.map { |pattern, replacement| replace_rule_to_form(pattern, replacement) } }
    rules if rules.all?
  end

  # An escaped literal between \A and \z is an exact match; anything else is shown as a regular
  # expression, as a /literal/ with its flags (Regexp#inspect) when it has any, so editing it keeps them.
  def self.replace_rule_to_form(pattern, replacement)
    return unless pattern.is_a?(Regexp) && replacement.is_a?(String)

    literal = pattern.source[/\A\\A((?:\\[^A-Za-z0-9]|(?!#{REPLACE_METACHARACTERS}).)+)\\z\z/, 1]
    from, match = if literal && pattern.options.nobits?(~Regexp::IGNORECASE)
                    [literal.gsub(/\\(.)/, '\1'), pattern.casefold? ? 'exact_ignore_case' : 'exact']
                  else
                    [pattern.options.zero? ? pattern.source : pattern.inspect, 'regexp']
                  end
    { 'from' => from, 'to' => replacement, 'match' => match }
  end

  # Inverse of .replace_rule_to_form: an exact match is a whole-value pattern like `/\AADD\z/` in NDRS
  # mappings. Nil for a regular expression that doesn't compile.
  def self.replace_pattern(from, match)
    return build_regexp(from) if match == 'regexp'

    escaped = from.gsub(REPLACE_METACHARACTERS) { |char| "\\#{char}" }
    Regexp.new("\\A#{escaped}\\z", match == 'exact' ? nil : Regexp::IGNORECASE)
  end

  def self.regexp_source(value) = value.is_a?(Regexp) ? value.source : value
end
