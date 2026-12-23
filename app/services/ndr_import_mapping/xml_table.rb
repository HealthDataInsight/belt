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
  class XmlTable < NdrImport::Xml::Table
    def self.all_valid_options = super + %w[shared_klass]

    # What a mapping gives the table, in the prototyper as well as bin/import.
    MAPPING_OPTIONS = (XML_OPTIONS + %w[shared_klass row_identifier]).freeze

    attr_reader :shared_klass

    def initialize(options = {})
      super
      return if shared_klass.nil? || klasses.include?(shared_klass)

      raise ArgumentError, "shared_klass #{shared_klass} is not the klass of any column"
    end

    # ndr_import yields a record element's klasses one at a time unless asked for them together.
    def yield_xml_record = true # rubocop:disable Naming/PredicateMethod -- ndr_import's option reader

    def transform_line(line, index)
      return enum_for(:transform_line, line, index) unless block_given?

      identifier = row_identifier_for(index)
      super do |records|
        shared, own = records.partition { |instance, _, _| shared?(instance) }
        shared_fields = shared.dig(0, 1) || { rawtext: {} }
        shared_fields = shared_fields.merge('row_identifier' => identifier) if identifier
        shared.each { |instance, _, record_index| yield instance, shared_fields, record_index }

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
        next [instance, columns] if shared?(instance)

        [instance, columns.each_with_index.map { |column, at| shared_column(shared, at) || column }]
      end
    end

    private

    def klasses = masked_mappings.keys.map { Import.base_klass(_1) }

    # The shared klass's column at +at+, unless ndr_import masked it out of the shared klass.
    def shared_column(shared, at) = shared.map { _1[at] }.find { !_1['do_not_capture'] }

    def shared?(instance) = shared_klass && Import.base_klass(instance) == shared_klass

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
