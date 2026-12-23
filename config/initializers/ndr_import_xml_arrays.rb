# ndr_import has no way to land a repeating XML element as an array. A field mapping with
# `array: true` collects every occurrence in a row into one list, in document order; a single
# occurrence is a one-item list, and blank occurrences are dropped, as the gem drops them. The
# column's raw value is a list too, of the same occurrences, under the column's own raw name.
#
# An element with more than one part, such as an attribute and its text, lands as a list of records:
# each part's column gives the same field, with `array: { part: <name> }`. Each occurrence of the
# element is one record holding every part, null where it has none; a record with no parts at all
# is dropped. The raw value is grouped the same way, by its column's part:
#
#   <Author role="writer">Ann</Author><Author>Bob</Author>
#   => [{ "role" => "writer", "name" => "Ann" }, { "role" => nil, "name" => "Bob" }]
#
# The parts can be child elements too, each record being the element that holds them:
#
#   <Category><Id>1</Id><Name>Fiction</Name></Category><Category><Id>3</Id></Category>
#   => [{ "id" => "1", "name" => "Fiction" }, { "id" => "3", "name" => nil }]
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
    gather(attributes[:rawtext], raw_slots, records_from: 2) if attributes[:rawtext]
    attributes
  end

  # Each slot is [its name, the part it gives (nil for array: true), the element it read, or nil
  # where its value is to be left out]. A list with fewer parts than +records_from+ is a list of
  # strings: a raw value is kept per source column, so it's records only where columns share it.
  def gather(values_by_name, slots, records_from: 1)
    slots.each do |name, entries|
      values = entries.filter_map do |slot, part, element|
        value = values_by_name.delete(slot).presence
        [value, part, element] if element
      end
      parts = entries.filter_map(&:second).uniq
      list = parts.size >= records_from ? records_of(values, parts) : values.filter_map(&:first)
      values_by_name[name] = list if list.any?
    end
  end

  # One record per element, in document order, with every part in the mapping's order: null where the
  # element has none.
  def records_of(values, parts)
    values.group_by(&:last).values.filter_map do |group|
      record = parts.index_with(nil).merge(group.to_h { |value, part, _| [part, value] })
      record if record.values.any?
    end
  end

  # A copy of line_mappings with each array field, and each array column's raw value, renamed to a
  # slot of its own, listed in +slots+/+raw_slots+ under the name they're gathered back to.
  def line_mappings_with_slots(line_mappings, slots, raw_slots)
    repeated = nil
    line_mappings.each_with_index.map do |column, index|
      next own_raw_named(column) unless Array(column['mappings']).any? { _1['array'] }

      repeated ||= repeated_in(line_mappings)
      column = column.deep_dup
      array_mappings = array_mappings_of(column)
      element = superseded?(column, repeated) ? nil : element_read_by(column)
      slot_column(column, array_mappings, [index, element], slots, raw_slots)
    end
  end

  # Renames each of a column's array fields, and its raw value, to a slot of its own.
  def slot_column(column, array_mappings, (index, element), slots, raw_slots)
    raw_field, raw_part = array_mappings.first.then { |field_mapping, part| [field_mapping['field'], part] }
    array_mappings.each do |field_mapping, part|
      field = field_mapping['field']
      field_mapping['field'] = slot(slots, field, [index, part, record_of(element, field, part)])
    end
    column['rawtext_name'] =
      slot(raw_slots, own_raw_name(column), [index, raw_part, record_of(element, raw_field, raw_part)])
    column
  end

  # Lists a new slot under +name+, returning the slot's own name.
  def slot(slots, name, (index, part, element))
    slots[name] << ["#{name}\0#{index}", part, element]
    slots[name].last.first
  end

  # A part's slots are grouped by the occurrence of its field's record element they read within.
  def record_of(element, field, part)
    return element unless element && part

    element.split('/').first(record_element(field).count('/') + 1).join('/')
  end

  # A list of records' record element: the innermost element every part's column reads within, as
  # an attribute or text of it (Author) or a child element (Category, holding Id and Name).
  def record_element(field)
    (@record_elements ||= {})[field] ||= common_path(columns.select { parted?(_1, field) }.map { element_read_by(_1) })
  end

  def parted?(column, field) = Array(column['mappings']).any? { _1['field'] == field && _1['array'].is_a?(Hash) }

  # The path every one of +paths+ starts with, '' if none.
  def common_path(paths)
    split = paths.map { _1.split('/') }
    split.reduce { |shared, path| shared.take_while.with_index { |step, at| step == path[at] } }.to_a.join('/')
  end

  # A column's array field mappings, each with its part (nil for array: true), their array: removed.
  def array_mappings_of(column)
    Array(column['mappings']).filter_map do |field_mapping|
      array = field_mapping.delete('array')
      [field_mapping, array.is_a?(Hash) ? array['part'] : nil] if array
    end
  end

  # The element a column reads: one occurrence of it, for a column ndr_import added for a repeat.
  def element_read_by(column) = [column.dig('xml_cell', 'relative_path'), column['column']].compact.join('/')

  def indexed?(element) = element.match?(/\[\d+\]/)

  # The mapping's columns (by repeat_key) whose element repeats in this record.
  def repeated_in(line_mappings) = line_mappings.filter_map { repeat_key(_1) if indexed?(element_read_by(_1)) }.to_set

  # Where an element repeats, ndr_import adds a column per occurrence, and the mapping's own column
  # reads blank -- unless only one occurrence has what it reads, such as an attribute the others
  # lack, which it would read a second time. So it's left out.
  def superseded?(column, repeated) = !indexed?(element_read_by(column)) && repeated.include?(repeat_key(column))

  # The raw name of the mapping's own column: a column ndr_import added for a repeat has it numbered.
  def own_raw_name(column)
    @own_raw_names ||= columns.each_with_object({}) { |own, names| names[repeat_key(own)] ||= raw_name(own) }
    @own_raw_names.fetch(repeat_key(column)) { raw_name(column) }
  end

  def raw_name(column) = (column['rawtext_name'] || column['column']).downcase

  # An element repeated directly in the record is a record per repeat, each read by a column ndr_import
  # added (Author[1], Author[2]); its raw value keeps the mapping's own raw name (author, not author[1]).
  def own_raw_named(column)
    indexed?(column['column'].to_s) ? column.merge('rawtext_name' => own_raw_name(column)) : column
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
