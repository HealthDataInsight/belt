module MappingsHelper
  # ndr_import maps dates/times to Date/DateTime/Time objects; render them
  # as plain dates rather than full ISO timestamps.
  def format_cell(value)
    return value.strftime("%Y-%m-%d") if value.respond_to?(:strftime)

    value.to_s
  end

  # Inverse of MappingPreview#parse_map, for pre-filling the map textarea.
  def map_to_text(map)
    return "" if map.blank?

    map.map { |from, to| "#{from} -> #{to}" }.join("\n")
  end

  # "01_simple.csv" -> "Simple", for the examples dropdown.
  def example_label(name)
    name.sub(/\A\d+_/, "").sub(/\.csv\z/, "").tr("_", " ").capitalize
  end
end
