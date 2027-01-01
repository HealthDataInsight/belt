class NdrImportMapping
  # ndr_import's XML table, reading each record element's klasses together, so that:
  #
  # - a klass the record has no element for is left out. ndr_import yields one for every klass the
  #   mapping has, every field blank.
  # - shared_klass, if the table names one, holds what every other klass's rows need, such as the
  #   record's id. It's written as its own table, one row per record, and its fields are copied
  #   into every other klass's row, each repeat of a section included.
  # - row_identifier works: ndr_import's XML table ignores it. index is the record's place in its
  #   file; uuid is a UUIDv7 (where ndr_import's tabular tables give a v4). Given a shared_klass,
  #   it's the shared klass's, copied in with its other fields.
  # - metadata_klass, if the table names one, is read once per file from everything outside its
  #   records (a header, say), with the same column mappings as a record, and written as one row
  #   per file. Records don't read its columns.
  # - the :filename column works: ndr_import adds it by inserting into each row, which an XML
  #   record isn't, so it's given the file's name here instead.
  # - the :xmlns column gives the file's root element's namespace URI (blank if it has none), on
  #   every klass's rows, e.g. which release of a standard the file follows.
  class XmlTable < NdrImport::Xml::Table
    def self.all_valid_options = super + %w[shared_klass metadata_klass]

    # What a mapping gives the table, in the prototyper as well as bin/import.
    MAPPING_OPTIONS = (XML_OPTIONS + %w[shared_klass metadata_klass row_identifier]).freeze

    attr_reader :shared_klass, :metadata_klass

    # The file's metadata element (XmlMetadata), read before its records.
    attr_writer :metadata

    # The name of the file being read, and its root element's namespace, for the virtual columns
    # (SourceExtractor sets them).
    attr_writer :filename, :xmlns

    def initialize(options = {})
      super
      { 'shared_klass' => shared_klass, 'metadata_klass' => metadata_klass }.each do |option, klass|
        next if klass.nil? || klasses.include?(klass)

        raise ArgumentError, "#{option} #{klass} is not the klass of any column"
      end
      if shared_klass && shared_klass == metadata_klass
        raise ArgumentError, 'shared_klass and metadata_klass must differ'
      end

      validate_shared_klass if shared_klass
      validate_record_name if metadata_klass
      validate_arrays
    end

    def read_metadata(path) = self.metadata = XmlMetadata.from_file(path, method(:record_element?))

    def metadata_from(root) = self.metadata = XmlMetadata.from_root(root, method(:record_element?))

    # The metadata klass's row, then the records'.
    def transform(lines, &)
      return enum_for(:transform, lines) unless block_given?

      yield_metadata(&) if metadata_klass && @metadata
      super
    end

    # ndr_import yields a record element's klasses one at a time unless asked for them together.
    def yield_xml_record = true # rubocop:disable Naming/PredicateMethod -- ndr_import's option reader

    def transform_line(line, index)
      return enum_for(:transform_line, line, index) unless block_given?

      identifier = row_identifier_for(index)
      super do |records|
        shared, own = shared_and_own(records)
        shared_fields = shared.dig(0, 1) || { rawtext: {} }
        shared_fields = shared_fields.merge('row_identifier' => identifier) if identifier
        # A shared element repeated in the record is a row each; the other klasses get the first's fields.
        shared.each do |instance, fields, record_index|
          fields = fields.merge('row_identifier' => identifier) if identifier
          yield instance, fields, record_index
        end

        own.reject { |_, fields, _| blank?(fields) }.each do |instance, fields, record_index|
          fields = fields.merge('row_identifier' => identifier) if identifier
          yield instance, with_shared(shared_fields, fields), record_index
        end
      end
    end

    # Each klass instance's columns, as ndr_import masks them, with the shared klass's columns
    # added to every other klass's, where Import and lineage need them.
    def klass_columns
      masks = masked_mappings
      return masks unless shared_klass

      shared = masks.select { |instance, _| shared?(instance) }.values
      masks.to_h do |instance, columns|
        next [instance, columns] if shared?(instance) || metadata?(instance)

        [instance, columns.each_with_index.map { |column, at| shared_column(shared, at) || column }]
      end
    end

    private

    # A virtual column is read like any other, but from no element, then given its value.
    def xml_line_from(line)
      virtual = { filename: @filename, xmlns: @xmlns }
      super.each_with_index.map do |value, at|
        virtual?(@augmented_columns[at]) ? virtual[column_name_from(@augmented_columns[at])] : value
      end
    end

    def build_xpath_from(column) = virtual?(column) ? NOTHING : super

    # Matches no element, so ndr_import (and the preview's tracking) read nothing for the column.
    NOTHING = 'self::node()[false()]'.freeze
    private_constant :NOTHING

    def virtual?(column) = %i[filename xmlns].include?(column_name_from(column))

    def klasses = masked_mappings.keys.map { Import.base_klass(_1) }

    # Every other klass's rows get one set of shared fields, so there can't be a Linkage#1 and a Linkage#2.
    def validate_shared_klass
      return unless klasses.count(shared_klass) > 1

      raise ArgumentError, "shared_klass #{shared_klass} must be one klass, not several numbered ones"
    end

    # An element name, then any path below it with no union (a | outside a [predicate]).
    RECORD_NAME = %r{\A[[:alpha:]_][[:word:].-]*(?:/(?:[^|\[]|\[[^\]]*\])*)?\z}
    private_constant :RECORD_NAME

    # The metadata is what's left without the records, which record_element? knows by name alone.
    def validate_record_name
      return if pattern_match_record_xpath || xml_record_xpath.to_s.match?(RECORD_NAME)

      raise ArgumentError, 'with a metadata_klass, xml_record_xpath must start with the name of the element ' \
                           "that is, or holds, a record, not #{xml_record_xpath.inspect}"
    end

    # array: is true, or { part: <name> } where a field is a list of records, each part read from one
    # occurrence of the same element (config/initializers/ndr_import_xml_arrays.rb).
    def validate_arrays
      arrays = columns.flat_map do |column|
        Array(column['mappings']).select { _1['array'] }.map { [_1['field'].to_s, _1['array'], column] }
      end
      arrays.each { |field, array, _| validate_array(field, array) }
      arrays.group_by(&:first).each { |field, list| validate_parts(field, list) }
    end

    def validate_array(field, array)
      return if array == true || (array.is_a?(Hash) && array.keys == ['part'] && array['part'].present?)

      raise ArgumentError, "field #{field}: array must be true or { part: <name> }, not #{array.inspect}"
    end

    def validate_parts(field, list)
      parts = list.map { _2.is_a?(Hash) ? _2['part'] : nil }
      return if parts.none?

      refuse_parts(field, 'give every column a part, or none') unless parts.all?
      twice = parts.detect { parts.count(_1) > 1 }
      refuse_parts(field, "part #{twice} is given twice") if twice

      return if record_element(field).present?

      elements = list.map { |*, column| element_read_by(column) }.uniq
      refuse_parts(field, "parts must be read within one element, not #{elements.to_sentence}")
    end

    def refuse_parts(field, problem) = raise(ArgumentError, "field #{field}: #{problem}")

    # The shared klass's column at +at+, unless ndr_import masked it out of the shared klass.
    def shared_column(shared, at) = shared.map { _1[at] }.find { !_1['do_not_capture'] }

    def shared?(instance) = shared_klass && Import.base_klass(instance) == shared_klass

    def metadata?(instance) = metadata_klass && Import.base_klass(instance) == metadata_klass

    # A record's shared klass instances, and its own; the metadata klass is read once per file instead.
    def shared_and_own(records)
      records.reject { |instance, _, _| metadata?(instance) }.partition { |instance, _, _| shared?(instance) }
    end

    # A child of the root that is a record, or holds them, by its name.
    def record_element?(name)
      return name.match?(@record_pattern ||= Regexp.new(xml_record_xpath)) if pattern_match_record_xpath

      name == (@record_name ||= xml_record_xpath.split('/').first)
    end

    # The preview's highlights pair what was read with the source's own records, which the
    # metadata isn't one of (config/initializers/ndr_import_capture_tracking.rb).
    def yield_metadata
      tracked = Thread.current[:ndr_import_xml_nodes]
      Thread.current[:ndr_import_xml_nodes] = nil
      augment_and_validate_column_mappings_for(@metadata)
      line = xml_line_from(@metadata)
      masked_mappings.each do |instance, mappings|
        yield instance, mapped_line(line, mappings), 0 if metadata?(instance)
      end
    ensure
      Thread.current[:ndr_import_xml_nodes] = tracked
    end

    def row_identifier_for(index)
      case row_identifier.to_s
      when 'index' then index
      when 'uuid' then SecureRandom.uuid_v7
      end
    end

    # No value, mapped or raw: the record has no element for the klass.
    def blank?(fields) = fields.except(:rawtext).values.all?(&:blank?) && fields[:rawtext].to_h.values.all?(&:blank?)

    def with_shared(shared_fields, fields)
      shared_fields.merge(fields).merge(rawtext: shared_fields[:rawtext].to_h.merge(fields[:rawtext].to_h))
    end
  end
end
