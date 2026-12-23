module Lineage
  # Column-level lineage worked out from an import's mapping alone, which each lineage format
  # (Lineage::OpenLineage, Lineage::Sqlglot) writes in its own way: the source's fields, and for
  # each output file's field, which source field(s) feed it and whether they pass through unchanged
  # (IDENTITY) or are changed on the way (TRANSFORMATION). Transformations are as OpenLineage's spec
  # describes them: https://openlineage.io/docs/spec/facets/dataset-facets/column_lineage_facet
  class Fields
    # Field mapping options that change the value on its way from source column to output field.
    TRANSFORMING_OPTIONS = %w[array clean daysafter format join map match replace split_char time].freeze
    # A non-tabular source has no columns, just text, so every field is captured from this one pseudo
    # field. That keeps the source's schema the same whichever mapping reads it.
    CONTENT = 'content'.freeze

    # inputs: the source's fields, [{'name', 'description'}].
    # outputs: {[klass, kind] => {output field => [{'field' => source field, 'transformations' => [...]}]}}.
    attr_reader :inputs, :outputs

    # Worked out now, from the mapping alone: reading the source rewrites a regexp column as the cell
    # it matched (a header, or a record's value if header_lines is wrong), which no lineage may carry.
    def initialize(import)
      @tables = import.tables
      @inputs = build_inputs
      @outputs = build_outputs
    end

    private

    # The source's fields, from every table. Only a plain tabular column is a real column in SOURCE:
    # non-tabular content, a fixed-width slice or a virtual column (:filename, :xmlns) is a pseudo field, so
    # its description says where its value really comes from.
    def build_inputs
      @tables.flat_map(&:columns).reject { |column| column['do_not_capture'] }.map do |column|
        { 'name' => source_field(column), 'description' => pseudo_field_description(column) }.compact
      end.uniq
    end

    # From ndr_import's own per-klass masking of every table's columns. Every "#n" instance of a klass,
    # from every table, shares its klass's files, as Import writes them.
    def build_outputs
      klass_columns = @tables.flat_map { NdrImportMapping.klass_columns(_1).to_a }
      klass_columns.each_with_object({}) do |(instance, columns), outputs|
        klass = Import.base_klass(instance)
        columns.reject { |column| column['do_not_capture'] }.each do |column|
          source = source_field(column)
          each_output_field(expand(column)) do |kind, field, transformation|
            inputs = ((outputs[[klass, kind]] ||= {})[field] ||= [])
            entry = { 'field' => source, 'transformations' => [transformation] }
            inputs << entry unless inputs.include?(entry)
          end
        end
      end
    end

    # Yields each [kind, output field, transformation] that COLUMN (expanded) feeds: its raw value,
    # named as NdrImport::Mapper#mapped_line names the rawtext key, and each of its mapped fields.
    def each_output_field(column, &)
      yield 'raw', (column['rawtext_name'] || column['column']).to_s.downcase, transformation(column, {})
      each_column_name_field(column, &)
      Array(column['mappings']).each do |field_mapping|
        yield 'mapped', field_mapping['field'].to_s, transformation(column, field_mapping) if field_mapping['field']
      end
    end

    # map_columname_to writes the mapping's name for the column, not any value from it, into a field
    # in both files. The column decides that value without its values being copied in: INDIRECT.
    def each_column_name_field(column)
      field = column['map_columname_to'].presence or return

      transformation = { 'type' => 'INDIRECT', 'description' => "map_columname_to: the column's name, not its value" }
      %w[raw mapped].each { |kind| yield kind, field.to_s, transformation }
    end

    def pseudo_field_description(column)
      if column['non_tabular_cell']
        "Pseudo field: the source's text, which each field is captured from"
      elsif column['unpack_pattern']
        "Pseudo field: unpacked with #{column['unpack_pattern'].inspect}"
      elsif column['column'] == :filename
        'Pseudo field: the source file name'
      elsif column['column'] == :xmlns
        "Pseudo field: the source file's XML namespace"
      end
    end

    # The name ndr_import itself gives a column (NdrImport::Table#column_names), or CONTENT, or a virtual column.
    def source_field(column)
      return CONTENT if column['non_tabular_cell']

      name = column['column'] || column['standard_mapping']
      case name
      when Regexp then name.source
      # A virtual column is not a source column: kept as the mapping writes it, so it can't be
      # mistaken for a real column called filename.
      when Symbol then name.inspect
      else name.to_s
      end
    end

    # A `standard_mapping:` column, unpacked with the column's own options merged over it by
    # NdrImport::Mapper#standard_mapping itself, exactly as the importer does, so no option it sets
    # (map_columname_to, rawtext_name, ...) is hidden.
    # ponytail: #standard_mapping is private, like #masked_mappings; CI breaks first if it changes.
    def expand(column)
      return column unless column['standard_mapping']

      @mapper ||= Object.new.extend(NdrImport::Mapper)
      @mapper.send(:standard_mapping, column['standard_mapping'], column) || column
    end

    # IDENTITY means the mapping doesn't change the value it reads. For non-tabular content that
    # value is what `capture` extracted, not the whole text. ponytail: that bends the spec's IDENTITY
    # a little, so the capture leads the description.
    def transformation(column, field_mapping)
      options = field_mapping.slice(*TRANSFORMING_OPTIONS)
      options['decode'] = column['decode'] if column['decode']
      steps = options.map { |option, value| "#{option}: #{value.inspect}" }
      steps.unshift(capture_description(column['non_tabular_cell'])) if column['non_tabular_cell']

      { 'type' => 'DIRECT', 'subtype' => options.empty? ? 'IDENTITY' : 'TRANSFORMATION',
        'description' => steps.join(', ').presence }.compact
    end

    def capture_description(cell)
      range = cell['lines']
      # A RegexpRange's #inspect includes its object id, different every run, so it's written like a Range.
      lines = if range.is_a?(RegexpRange)
                "#{range.begin.inspect}#{range.excl ? '...' : '..'}#{range.end.inspect}"
              else
                range.inspect
              end
      "capture lines #{lines} with #{cell['capture'].inspect}" +
        (cell['join'] ? " joined with #{cell['join'].inspect}" : '')
    end
  end
end
