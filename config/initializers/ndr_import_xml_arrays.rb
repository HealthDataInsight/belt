# ndr_import has no way to land a repeating XML element as an array. A field mapping with
# `array: true` collects every occurrence in a row into one list, in document order; a single
# occurrence is a one-item list, and blank occurrences are dropped, as the gem drops them. The
# column's raw value is a list too, of the same occurrences, under the column's own raw name.
#
# Left to itself, ndr_import makes each repeat a record of its own, so an array column implies the
# xml_cell settings that keep its repeats in one row (ImpliedXmlCell). Then each occurrence's field
# (and raw value) gets a temporary name of its own, so the gem's own mapped_line maps it, and the
# values are gathered back under the field's (and column's raw) name (NdrImportXmlArrays).
# ponytail: local override; propose `array:` upstream to ndr_import and drop this once merged.
module NdrImportXmlArrays
  # An array column's repeats stay in one row: directly in the record, by not building a record per
  # repeat (build_new_record: false); inside a klass_section, by numbering rows by the section alone,
  # so one section holding several repeats is still one row (multiple: true). A setting the mapping
  # gives itself wins.
  #
  # Also, ndr_import assumes a repeating column has an xml_cell, and fails (NoMethodError) on an
  # element repeated directly in the record whose column has none; it's given an empty one.
  module ImpliedXmlCell
    def initialize(existing_column, *rest)
      existing_column = existing_column.merge('xml_cell' => {}) unless existing_column['xml_cell']
      super
      return unless Array(existing_column['mappings']).any? { _1['array'] }

      xml_cell = existing_column['xml_cell'] || {}
      if klass_section_xpath
        @repeating_item = true unless xml_cell.key?('multiple')
      else
        @build_new_record = false unless xml_cell.key?('build_new_record')
      end
    end
  end

  private

  def mapped_line(line, line_mappings)
    slots = Hash.new { |hash, name| hash[name] = [] }
    raw_slots = Hash.new { |hash, name| hash[name] = [] }
    attributes = super(line, line_mappings_with_slots(line_mappings, slots, raw_slots))
    gather(attributes, slots)
    gather(attributes[:rawtext], raw_slots) if attributes[:rawtext]
    attributes
  end

  def gather(values_by_name, slots)
    slots.each do |name, slot_names|
      values = slot_names.filter_map { values_by_name.delete(_1).presence }
      values_by_name[name] = values if values.any?
    end
  end

  # A copy of line_mappings with each array field, and each array column's raw value, renamed to a
  # slot of its own, listed in +slots+/+raw_slots+ under the name they're gathered back to.
  def line_mappings_with_slots(line_mappings, slots, raw_slots)
    line_mappings.deep_dup.each_with_index.map do |column, index|
      array_mappings = Array(column['mappings']).select { _1.delete('array') }
      next column if array_mappings.empty?

      array_mappings.each do |field_mapping|
        slots[field_mapping['field']] << (field_mapping['field'] = "#{field_mapping['field']}\0#{index}")
      end
      raw_name = own_raw_name(column)
      raw_slots[raw_name] << (column['rawtext_name'] = "#{raw_name}\0#{index}")
      column
    end
  end

  # The raw name of the mapping's own column: a column ndr_import added for a repeat has it numbered.
  def own_raw_name(column)
    own = columns.find { repeat_key(_1) == repeat_key(column) } || column
    (own['rawtext_name'] || own['column']).downcase
  end

  # The same for a mapping's own column and every column ndr_import adds for its repeats, which
  # differ only by [n] indices.
  def repeat_key(column)
    unindexed = ->(path) { path.to_s.gsub(/\[\d+\]/, '') }
    [unindexed.call(column['column']), unindexed.call(column.dig('xml_cell', 'relative_path')),
     column.dig('xml_cell', 'attribute')]
  end
end

Rails.application.config.to_prepare do
  NdrImport::Xml::Table.prepend(NdrImportXmlArrays)
  NdrImport::Xml::ColumnMapping.prepend(NdrImportXmlArrays::ImpliedXmlCell)
end
