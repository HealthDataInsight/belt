# Runs pasted source data through an ndr_import mapping assembled from form input (see
# MappingsController#build_mapping). Column/field-mapping values arrive as plain strings
# (form fields don't have types), so this is also where they're coerced into what
# NdrImport::Table actually expects (e.g. `clean` needs a Symbol, not a String).
class MappingPreview
  Row = Struct.new(:index, :klass, :fields, keyword_init: true)
  Result = Struct.new(:columns, :rows, :error, keyword_init: true)

  DEFAULT_KLASS = "Record"
  DEFAULT_HEADER_LINES = 1

  def self.call(...) = new(...).call

  def initialize(source:, mapping:, delimiter: ",")
    @source = source.to_s
    @mapping = mapping || {}
    @delimiter = delimiter.presence || ","
  end

  def call
    rows = build_rows
    columns = rows.flat_map { |row| row.fields.keys }.uniq
    Result.new(columns: columns, rows: rows, error: nil)
  rescue StandardError => e
    Result.new(columns: [], rows: [], error: e.message)
  end

  private

  def build_rows
    table = build_table

    # A non-tabular table (loaded straight from an example's YAML) parses raw report text by
    # line pattern, not delimited columns, so it transforms whole lines rather than CSV rows.
    lines = table.is_a?(NdrImport::NonTabular::Table) ? @source.each_line : CSV.parse(@source, col_sep: @delimiter)

    table.transform(lines).map do |klass, fields, index|
      Row.new(index: index, klass: klass, fields: fields.except(:rawtext))
    end
  end

  def build_table
    return @mapping if @mapping.is_a?(NdrImport::Table)

    columns = fetch(@mapping, :columns)
    raise "Add at least one column with a field to map it to" if columns.blank?

    NdrImport::Table.new(
      "klass" => fetch(@mapping, :klass).presence || DEFAULT_KLASS,
      "header_lines" => fetch(@mapping, :header_lines).presence&.to_i || DEFAULT_HEADER_LINES,
      "footer_lines" => 0,
      "columns" => columns.map { |column| build_column(column) }
    )
  end

  def build_column(column)
    built = {
      "column" => fetch(column, :column),
      "mappings" => Array(fetch(column, :mappings)).map { |field_mapping| build_field_mapping(field_mapping) }
    }
    built["do_not_capture"] = true if truthy?(fetch(column, :do_not_capture))

    # Order matters: a base64-encoded Word document must be decoded from base64 before its
    # bytes can be read as a document, so :word_doc can only ever come after :base64.
    decode = []
    decode << :base64 if truthy?(fetch(column, :decode_base64))
    decode << :word_doc if truthy?(fetch(column, :decode_word_doc))
    built["decode"] = decode if decode.present?

    built
  end

  def build_field_mapping(field_mapping)
    mapping = { "field" => fetch(field_mapping, :field) }
    mapping["format"] = fetch(field_mapping, :format) if fetch(field_mapping, :format).present?
    mapping["time"] = true if truthy?(fetch(field_mapping, :time))
    mapping["clean"] = fetch(field_mapping, :clean).to_sym if fetch(field_mapping, :clean).present?
    mapping["match"] = fetch(field_mapping, :match) if fetch(field_mapping, :match).present?
    mapping["daysafter"] = fetch(field_mapping, :daysafter) if fetch(field_mapping, :daysafter).present?
    mapping["validates"] = { "presence" => true } if truthy?(fetch(field_mapping, :validates_presence))
    mapping["priority"] = fetch(field_mapping, :priority).to_i if fetch(field_mapping, :priority).presence

    if fetch(field_mapping, :order).presence
      mapping["order"] = fetch(field_mapping, :order).to_i
      # Not blank?-guarded: a join separator can legitimately be a single space, which
      # ActiveSupport treats as blank. Whether to join at all is decided by `order`, above.
      mapping["join"] = fetch(field_mapping, :join).to_s
      mapping["compact"] = false if truthy?(fetch(field_mapping, :keep_blank_values))
    end

    if fetch(field_mapping, :zip_order).presence
      mapping["zip_order"] = fetch(field_mapping, :zip_order).to_i
      mapping["split_char"] = fetch(field_mapping, :split_char) if fetch(field_mapping, :split_char).present?
    end

    map = parse_map(fetch(field_mapping, :map))
    mapping["map"] = map if map.present?

    mapping
  end

  # The map textarea holds one "from -> to" replacement per line.
  def parse_map(text)
    return {} if text.blank?

    text.to_s.each_line.filter_map do |line|
      from, to = line.split("->", 2).map { |part| part.to_s.strip }
      [from, to] if from.present?
    end.to_h
  end

  def truthy?(value)
    ActiveModel::Type::Boolean.new.cast(value)
  end

  def fetch(hash, key)
    hash[key] || hash[key.to_s]
  end
end
