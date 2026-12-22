# ndr_import has no way to land a repeating XML element as an array. A field mapping with
# `array: true` (on an `xml_cell: {multiple: true}` column) collects every occurrence in a row into
# one list, in document order. Each occurrence's field gets a temporary name of its own, so the
# gem's own mapped_line maps it, and then the values are gathered back under the field's name.
# A single occurrence is a one-item list. Blank occurrences are dropped, as the gem drops them.
# ponytail: local override; propose `array:` upstream to ndr_import and drop this once merged.
module NdrImportXmlArrays
  private

  def mapped_line(line, line_mappings)
    slots = Hash.new { |hash, field| hash[field] = [] }
    attributes = super(line, line_mappings_with_slots(line_mappings, slots))
    slots.each do |field, names|
      values = names.filter_map { attributes.delete(_1) }
      attributes[field] = values if values.any?
    end
    attributes
  end

  # A copy of line_mappings, each array field renamed to a slot of its own, listed in +slots+.
  def line_mappings_with_slots(line_mappings, slots)
    line_mappings.deep_dup.each_with_index.map do |column, index|
      Array(column['mappings']).each do |field_mapping|
        next unless field_mapping.delete('array')

        slot = "#{field_mapping['field']}\0#{index}"
        slots[field_mapping['field']] << slot
        field_mapping['field'] = slot
      end
      column
    end
  end
end

Rails.application.config.to_prepare do
  NdrImport::Xml::Table.prepend(NdrImportXmlArrays)
end
