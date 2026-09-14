# Translates between this app's flat form-param mapping hash (the shape the form
# fields in app/views/mappings read/write) and the hash shape a real ndr_import
# mapping file uses (the shape NdrImport::Table/NdrImport::NonTabular::Table expect).
#
# Which direction a hash is in is told apart by "mapping_type" (form shape, an
# explicit field the form's <select> sets) vs. the presence of "start_line_pattern"
# (ndr_import shape — the one field the gem itself requires for non-tabular
# mappings, so it doubles as the discriminator without adding an app-only key to
# the exported YAML).
#
# .build patches submitted form params onto a copy of the mapping as it stood before this
# request (its "baseline") rather than reconstructing it from scratch, so anything the form
# has no field for -- canonical_name, filename_pattern, remove_lines, a non_tabular_cell's
# dynamic RegexpRange, a regex's case-insensitive flag, standard_mapping's own implied field
# mappings -- survives a form save untouched instead of silently vanishing. Only fields the
# form actually edited get overridden; the caller (MappingsController) supplies the baseline
# by parsing whatever's still in the YAML tab, since both panes always submit together.
class NdrImportMapping
  DEFAULT_KLASS = "Record"
  DEFAULT_HEADER_LINES = 1

  # Builds the real NdrImport::Table (or FixedWidth::Table/NonTabular::Table) a normalized
  # mapping describes, so both MappingPreview (browser) and transform:run (CLI) run data
  # through the exact same table -- told apart the same way .to_form_hash/.fixed_width? are.
  def self.build_table(mapping)
    columns = Array(mapping["columns"])
    raise "Add at least one column with a field to map it to" if columns.blank?

    if non_tabular?(mapping)
      NdrImport::NonTabular::Table.new(
        "klass" => mapping["klass"] || DEFAULT_KLASS,
        "start_line_pattern" => mapping["start_line_pattern"],
        "end_line_pattern" => mapping["end_line_pattern"],
        "start_in_a_record" => mapping["start_in_a_record"],
        "end_in_a_record" => mapping["end_in_a_record"],
        "columns" => columns
      )
    elsif fixed_width?(mapping)
      # No header_lines: consume_header_line assumes a pre-split column array, which a raw
      # fixed-width line isn't -- every real fixed-width mapping in the wild uses header_lines: 0.
      NdrImport::FixedWidth::Table.new(
        "klass" => mapping["klass"] || DEFAULT_KLASS,
        "header_lines" => 0,
        "footer_lines" => mapping["footer_lines"] || 0,
        "columns" => columns
      )
    else
      NdrImport::Table.new(
        "klass" => mapping["klass"] || DEFAULT_KLASS,
        "header_lines" => mapping["header_lines"] || DEFAULT_HEADER_LINES,
        "footer_lines" => mapping["footer_lines"] || 0,
        "columns" => columns
      )
    end
  end

  def self.non_tabular?(mapping)
    mapping.key?("start_line_pattern")
  end

  def self.build(raw, baseline: {})
    baseline = baseline.is_a?(Hash) ? baseline.dup : {}
    mapping_type = fetch(raw, :mapping_type).to_s
    if mapping_type == "non_tabular"
      baseline.delete("header_lines")
      build_non_tabular(raw, baseline)
    else
      %w[start_line_pattern end_line_pattern start_in_a_record end_in_a_record].each { |key| baseline.delete(key) }
      build_tabular(raw, baseline, fixed_width: mapping_type == "fixed_width")
    end
  end

  # A loaded mapping can be a plain Hash, an Array wrapping one (ndr_import mapping files can
  # define more than one table per file; this app only ever uses the first), or a real
  # NdrImport::Table instance (when the YAML used a `!ruby/object:...` tag) -- reduce all three
  # to the same plain "ndr_import shape" Hash the rest of the app deals in.
  def self.normalize(loaded)
    loaded = loaded.first if loaded.is_a?(Array)
    loaded.is_a?(NdrImport::Table) ? hash_from_table(loaded) : loaded
  end

  def self.to_form_hash(mapping)
    if mapping.is_a?(Hash) && mapping.key?("start_line_pattern")
      non_tabular_to_form(mapping)
    else
      tabular_to_form(mapping, fixed_width: mapping.is_a?(Hash) && fixed_width?(mapping))
    end
  end

  # A fixed-width mapping has the exact same top-level shape as a plain tabular one (no field of
  # its own to key off, unlike non-tabular's "start_line_pattern") -- told apart only by whether
  # any of its columns carry an `unpack_pattern`.
  def self.fixed_width?(mapping)
    Array(mapping["columns"]).any? { |column| column["unpack_pattern"].present? }
  end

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

  def self.build_tabular(raw, baseline, fixed_width: false)
    baseline.merge(
      "klass" => fetch(raw, :klass).presence,
      "header_lines" => fetch(raw, :header_lines).presence&.to_i,
      "columns" => build_columns(raw, baseline, non_tabular: false, fixed_width: fixed_width)
    ).compact
  end

  def self.build_non_tabular(raw, baseline)
    baseline.merge(
      "klass" => fetch(raw, :klass).presence,
      "start_line_pattern" => patch_regexp(fetch(raw, :start_line_pattern), baseline["start_line_pattern"]),
      "end_line_pattern" => patch_regexp(fetch(raw, :end_line_pattern), baseline["end_line_pattern"]),
      "start_in_a_record" => truthy?(fetch(raw, :start_in_a_record)) || nil,
      "end_in_a_record" => truthy?(fetch(raw, :end_in_a_record)) || nil,
      "columns" => build_columns(raw, baseline, non_tabular: true)
    ).compact
  end

  def self.tabular_to_form(mapping, fixed_width: false)
    {
      "mapping_type" => fixed_width ? "fixed_width" : "tabular",
      "klass" => mapping["klass"],
      "header_lines" => mapping["header_lines"],
      "columns" => Array(mapping["columns"]).map { |column| column_to_form(column, non_tabular: false, fixed_width: fixed_width) }
    }
  end

  def self.non_tabular_to_form(mapping)
    {
      "mapping_type" => "non_tabular",
      "klass" => mapping["klass"],
      "start_line_pattern" => regexp_source(mapping["start_line_pattern"]),
      "end_line_pattern" => regexp_source(mapping["end_line_pattern"]),
      "start_in_a_record" => mapping["start_in_a_record"],
      "end_in_a_record" => mapping["end_in_a_record"],
      "columns" => Array(mapping["columns"]).map { |column| column_to_form(column, non_tabular: true) }
    }
  end

  # Matches each submitted column to the baseline column at the same param key (e.g.
  # "columns[2][...]" always means baseline column index 2, however many other columns were
  # added or removed around it -- see MappingsController's column/field-mapping index comment),
  # so a removed column's data doesn't bleed into whichever column now happens to sit at its
  # old position. A key beyond baseline's length is a brand new column: no baseline to patch.
  def self.build_columns(raw, baseline, non_tabular:, fixed_width: false)
    baseline_columns = Array(baseline["columns"])
    as_pairs(fetch(raw, :columns)).filter_map do |key, column|
      next if fetch(column, :column).blank? && fetch(column, :standard_mapping).blank?

      build_column(column, baseline_columns[key.to_i] || {}, non_tabular: non_tabular, fixed_width: fixed_width)
    end
  end

  def self.build_column(column, baseline_column, non_tabular:, fixed_width: false)
    cell = non_tabular ? patch_non_tabular_cell(column, baseline_column["non_tabular_cell"]) : nil
    return nil if non_tabular && cell.nil?

    decode = []
    decode << :base64 if truthy?(fetch(column, :decode_base64))
    decode << :word_doc if truthy?(fetch(column, :decode_word_doc))

    standard_mapping = fetch(column, :standard_mapping).presence
    mappings = build_field_mappings(column, baseline_column)

    built = baseline_column.merge(
      # A column relying purely on `standard_mapping:` for its name/mappings has neither key of
      # its own -- if the form hasn't actually overridden either (the "column" field still shows
      # just the standard_mapping fallback name, and no field mappings were added on top), leave
      # them out rather than writing back a "column:"/"mappings: []" that wasn't there before.
      # Kept alongside "column" rather than instead of it: ndr_import merges a standard_mapping's
      # own field mappings in underneath whatever this column defines, so preserving the link is
      # what keeps `standard_mapping: surname`-style columns capturing anything at all once the
      # form round-trips them -- the form has nowhere to show/edit that implied mapping directly.
      "column" => patch_column_name(column, baseline_column, standard_mapping),
      "standard_mapping" => standard_mapping,
      "do_not_capture" => truthy?(fetch(column, :do_not_capture)) || nil,
      "decode" => decode.presence,
      "mappings" => (mappings.presence unless mappings.empty? && baseline_column["mappings"].blank?)
    )
    built["non_tabular_cell"] = cell if non_tabular
    built["unpack_pattern"] = fetch(column, :unpack_pattern).presence if fixed_width

    built.compact
  end

  def self.patch_column_name(column, baseline_column, standard_mapping)
    return fetch(column, :column) if baseline_column["column"].present? || standard_mapping.blank?

    submitted = fetch(column, :column)
    submitted.blank? || submitted == standard_mapping ? nil : submitted
  end

  def self.column_to_form(column, non_tabular:, fixed_width: false)
    decode = Array(column["decode"]).map(&:to_s)
    form = {
      # A column defined via `standard_mapping:` instead of `column:` has no name of its own —
      # fall back to the standard mapping's name so the field doesn't render blank, mirroring
      # NdrImport::NonTabular::ColumnMapping's own name-fallback chain.
      "column" => column["column"] || column["standard_mapping"],
      "standard_mapping" => column["standard_mapping"],
      "do_not_capture" => column["do_not_capture"],
      "decode_base64" => decode.include?("base64"),
      "decode_word_doc" => decode.include?("word_doc"),
      "mappings" => Array(column["mappings"]).map { |field_mapping| field_mapping_to_form(field_mapping) }
    }
    form.merge!(non_tabular_cell_to_form(column["non_tabular_cell"])) if non_tabular
    form["unpack_pattern"] = column["unpack_pattern"] if fixed_width

    form
  end

  # `lines`/`capture` are only overridden when the submitted form value actually differs from
  # what the baseline cell itself would render into that form -- i.e. the user touched the
  # field. Left alone, the baseline's original value survives verbatim: a dynamic RegexpRange
  # for `lines`, or a case-insensitive `capture` regex, neither of which the form can produce.
  # `join`/`preserve_blank_lines` (not form fields at all) always just pass through baseline.
  def self.patch_non_tabular_cell(column, baseline_cell)
    baseline_cell ||= {}
    rendered = non_tabular_cell_to_form(baseline_cell)

    lines_changed = fetch(column, :non_tabular_lines_from).to_s != rendered["non_tabular_lines_from"].to_s ||
                    fetch(column, :non_tabular_lines_to).to_s != rendered["non_tabular_lines_to"].to_s
    capture_changed = fetch(column, :non_tabular_capture).to_s != rendered["non_tabular_capture"].to_s

    lines = lines_changed ? build_lines(fetch(column, :non_tabular_lines_from), fetch(column, :non_tabular_lines_to)) : baseline_cell["lines"]
    capture = capture_changed ? build_regexp(fetch(column, :non_tabular_capture)) : baseline_cell["capture"]
    return nil unless lines && capture

    baseline_cell.merge("lines" => lines, "capture" => capture)
  end

  def self.build_lines(from, to)
    from = from.presence&.to_i
    return nil unless from

    to = to.presence&.to_i
    to && to != from ? (from..to) : from
  end

  def self.non_tabular_cell_to_form(cell)
    cell ||= {}
    lines = cell["lines"]
    from, to = case lines
               when Range then [lines.begin, lines.end]
               when Integer then [lines, lines]
               end

    {
      "non_tabular_lines_from" => from,
      "non_tabular_lines_to" => to,
      "non_tabular_capture" => regexp_source(cell["capture"])
    }
  end

  # Matches each submitted field-mapping to the baseline one at the same param key, same
  # reasoning as build_columns. Preserves whatever the form can't represent per field-mapping
  # (e.g. `replace`, `unpack_pattern`, `rawtext_name`, `map_columname_to`).
  def self.build_field_mappings(column, baseline_column)
    baseline_mappings = Array(baseline_column["mappings"])
    as_pairs(fetch(column, :mappings)).filter_map do |key, field_mapping|
      next if fetch(field_mapping, :field).blank?

      build_field_mapping(field_mapping, baseline_mappings[key.to_i] || {})
    end
  end

  def self.build_field_mapping(field_mapping, baseline_fm)
    order = fetch(field_mapping, :order).presence
    zip_order = fetch(field_mapping, :zip_order).presence

    baseline_fm.merge(
      "field" => fetch(field_mapping, :field),
      "format" => fetch(field_mapping, :format).presence,
      "time" => truthy?(fetch(field_mapping, :time)) || nil,
      "clean" => fetch(field_mapping, :clean).presence&.to_sym,
      "match" => fetch(field_mapping, :match).presence,
      "daysafter" => fetch(field_mapping, :daysafter).presence,
      "validates" => (truthy?(fetch(field_mapping, :validates_presence)) ? { "presence" => true } : nil),
      "priority" => fetch(field_mapping, :priority).presence&.to_i,
      "order" => order&.to_i,
      # Not blank?-guarded: a join separator can legitimately be a single space, which
      # ActiveSupport treats as blank. Whether to join at all is decided by `order`, above.
      "join" => (order ? fetch(field_mapping, :join).to_s : nil),
      "compact" => (order && truthy?(fetch(field_mapping, :keep_blank_values)) ? false : nil),
      "zip_order" => zip_order&.to_i,
      "split_char" => (zip_order ? fetch(field_mapping, :split_char).presence : nil),
      "map" => parse_map(fetch(field_mapping, :map)).presence
    ).compact
  end

  def self.field_mapping_to_form(field_mapping)
    {
      "field" => field_mapping["field"],
      "format" => field_mapping["format"],
      "time" => field_mapping["time"],
      "clean" => field_mapping["clean"]&.to_s,
      "match" => field_mapping["match"],
      "daysafter" => field_mapping["daysafter"],
      "validates_presence" => field_mapping.dig("validates", "presence") == true,
      "priority" => field_mapping["priority"],
      "order" => field_mapping["order"],
      "join" => field_mapping["join"],
      "keep_blank_values" => field_mapping["compact"] == false,
      "zip_order" => field_mapping["zip_order"],
      "split_char" => field_mapping["split_char"],
      "map" => field_mapping["map"]
    }
  end

  # The map textarea holds one "from -> to" replacement per line; already-parsed hashes
  # (e.g. loaded from YAML) pass through.
  def self.parse_map(value)
    return value if value.is_a?(Hash)
    return {} if value.blank?

    value.to_s.each_line.filter_map do |line|
      from, to = line.split("->", 2).map { |part| part.to_s.strip }
      [from, to] if from.present?
    end.to_h
  end

  def self.build_regexp(pattern)
    return nil if pattern.blank?

    Regexp.new(pattern)
  rescue RegexpError
    nil
  end

  # If the submitted plain-text value is unchanged from what the baseline's own value would
  # itself render into that same form representation, the user hasn't touched this field --
  # keep the baseline's original (possibly richer, e.g. carrying regex flags) value rather than
  # rebuilding a plain approximation of it. If it differs, they've provided a new value, so
  # build fresh from what they typed (necessarily the simpler, form-representable shape).
  def self.patch_regexp(form_text, baseline_value)
    return baseline_value if form_text.to_s == regexp_source(baseline_value).to_s

    build_regexp(form_text)
  end

  def self.regexp_source(value)
    value.is_a?(Regexp) ? value.source : value
  end

  def self.truthy?(value)
    ActiveModel::Type::Boolean.new.cast(value)
  end

  def self.fetch(hash, key)
    hash[key] || hash[key.to_s]
  end

  # Submitted columns/mappings are keyed by their original param index ("0", "2", ...), which
  # `ActionController::Parameters`/Hash preserve in insertion order; a plain Array (e.g. from a
  # test, or a freshly-built form_hash with no gaps) is treated as already being 0, 1, 2, ...
  def self.as_pairs(value)
    return [] if value.blank?
    return value.each_pair.to_a if value.respond_to?(:each_pair)

    Array(value).each_with_index.map { |v, i| [i.to_s, v] }
  end
end
