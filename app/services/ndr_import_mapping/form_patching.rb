class NdrImportMapping
  # .build patches submitted form params onto a copy of the mapping as it stood before this
  # request (its "baseline") rather than reconstructing it from scratch, so anything the form
  # has no field for -- canonical_name, filename_pattern, remove_lines, a non_tabular_cell's
  # dynamic RegexpRange, a regex's case-insensitive flag, standard_mapping's own implied field
  # mappings -- survives a form save untouched instead of silently vanishing. Only fields the
  # form actually edited get overridden; the caller (MappingsController) supplies the baseline
  # by parsing whatever's still in the YAML tab, since both panes always submit together.
  #
  # Extended into NdrImportMapping, so these are its class methods; they use its
  # non_tabular_cell_to_form/regexp_source to tell which form fields were actually edited.
  module FormPatching
    def build(raw, baseline: {})
      baseline = (baseline.is_a?(Hash) ? baseline : {}).merge('row_identifier' => fetch(raw, :row_identifier).presence)
      mapping_type = fetch(raw, :mapping_type).to_s
      drop_xml_options!(baseline) unless mapping_type == 'xml'
      if mapping_type == 'non_tabular'
        baseline.delete('header_lines')
        build_non_tabular(raw, baseline)
      else
        NON_TABULAR_TABLE_OPTIONS.each { |key| baseline.delete(key) }
        build_tabular(raw, baseline, fixed_width: mapping_type == 'fixed_width', xml: mapping_type == 'xml')
      end
    end

    # An XML table has no header lines, and keeps a blank xml_record_xpath so it's still read as XML.
    def build_tabular(raw, baseline, fixed_width: false, xml: false)
      baseline.merge(
        'klass' => fetch(raw, :klass).presence,
        'header_lines' => (fetch(raw, :header_lines).presence&.to_i unless xml),
        'xml_record_xpath' => (fetch(raw, :xml_record_xpath).to_s if xml),
        'columns' => build_columns(raw, baseline, non_tabular: false, fixed_width: fixed_width),
        **(xml ? xml_table_options(raw) : {})
      ).compact
    end

    def build_non_tabular(raw, baseline)
      baseline.merge(
        'klass' => fetch(raw, :klass).presence,
        'start_line_pattern' => patch_regexp(fetch(raw, :start_line_pattern), baseline['start_line_pattern']),
        'end_line_pattern' => patch_regexp(fetch(raw, :end_line_pattern), baseline['end_line_pattern']),
        'start_in_a_record' => truthy?(fetch(raw, :start_in_a_record)) || nil,
        'end_in_a_record' => truthy?(fetch(raw, :end_in_a_record)) || nil,
        'columns' => build_columns(raw, baseline, non_tabular: true)
      ).compact
    end

    # Matches each submitted column to the baseline column at the same param key (e.g.
    # "columns[2][...]" always means baseline column index 2, however many other columns were
    # added or removed around it -- see MappingsController's column/field-mapping index comment),
    # so a removed column's data doesn't bleed into whichever column now happens to sit at its
    # old position. A key beyond baseline's length is a brand new column: no baseline to patch.
    def build_columns(raw, baseline, non_tabular:, fixed_width: false)
      baseline_columns = Array(baseline['columns'])
      as_pairs(fetch(raw, :columns)).filter_map do |key, column|
        next if fetch(column, :column).blank? && fetch(column, :standard_mapping).blank?

        build_column(column, baseline_columns[key.to_i] || {}, non_tabular: non_tabular, fixed_width: fixed_width)
      end
    end

    def build_column(column, baseline_column, non_tabular:, fixed_width: false)
      cell = non_tabular ? patch_non_tabular_cell(column, baseline_column['non_tabular_cell']) : nil
      return nil if non_tabular && cell.nil?

      standard_mapping = fetch(column, :standard_mapping).presence
      built = baseline_column.merge(
        # A column relying purely on `standard_mapping:` for its name/mappings has neither key of
        # its own -- if the form hasn't actually overridden either (the "column" field still shows
        # just the standard_mapping fallback name, and no field mappings were added on top), leave
        # them out rather than writing back a "column:"/"mappings: []" that wasn't there before.
        # Kept alongside "column" rather than instead of it: ndr_import merges a standard_mapping's
        # own field mappings in underneath whatever this column defines, so preserving the link is
        # what keeps `standard_mapping: surname`-style columns capturing anything at all once the
        # form round-trips them -- the form has nowhere to show/edit that implied mapping directly.
        'column' => patch_column_name(column, baseline_column, standard_mapping),
        'standard_mapping' => standard_mapping,
        'klass' => build_klass(fetch(column, :klass)),
        'do_not_capture' => truthy?(fetch(column, :do_not_capture)) || nil,
        'decode' => build_decode(column),
        # The form's XML fields are blank for any other type, so this leaves its columns alone.
        'xml_cell' => patch_xml_cell(column, baseline_column['xml_cell']),
        'mappings' => build_field_mappings(column, baseline_column).presence
      )
      built['non_tabular_cell'] = cell if non_tabular
      built['unpack_pattern'] = fetch(column, :unpack_pattern).presence if fixed_width

      built.compact
    end

    # "A, B" -> %w[A B]; a single klass stays a plain String, the shape hand-written mappings use.
    def build_klass(text)
      klasses = text.to_s.split(',').map(&:strip).compact_blank
      klasses.one? ? klasses.first : klasses.presence
    end

    def build_decode(column)
      decode = []
      decode << :base64 if truthy?(fetch(column, :decode_base64))
      decode << :word_doc if truthy?(fetch(column, :decode_word_doc))
      decode.presence
    end

    def patch_column_name(column, baseline_column, standard_mapping)
      submitted = column_name(fetch(column, :column))
      return submitted if baseline_column['column'].present? || standard_mapping.blank?

      submitted.blank? || submitted == standard_mapping ? nil : submitted
    end

    # `lines`/`capture` are only overridden when the submitted form value actually differs from
    # what the baseline cell itself would render into that form -- i.e. the user touched the
    # field. Left alone, the baseline's original value survives verbatim: a dynamic RegexpRange
    # for `lines`, or a case-insensitive `capture` regex, neither of which the form can produce.
    # `join`/`preserve_blank_lines` (not form fields at all) always just pass through baseline.
    def patch_non_tabular_cell(column, baseline_cell)
      baseline_cell ||= {}
      from = fetch(column, :non_tabular_lines_from)
      to = fetch(column, :non_tabular_lines_to)
      rendered = non_tabular_cell_to_form(baseline_cell)
      lines_changed = from.to_s != rendered['non_tabular_lines_from'].to_s ||
                      to.to_s != rendered['non_tabular_lines_to'].to_s

      lines = lines_changed ? build_lines(from, to) : baseline_cell['lines']
      capture = patch_regexp(fetch(column, :non_tabular_capture), baseline_cell['capture'])
      return nil unless lines && capture

      baseline_cell.merge('lines' => lines, 'capture' => capture)
    end

    def build_lines(from, to)
      from = from.presence&.to_i
      return nil unless from

      to = to.presence&.to_i
      to && to != from ? (from..to) : from
    end

    # Matches each submitted field-mapping to the baseline one at the same param key, same
    # reasoning as build_columns. Preserves whatever the form can't represent per field-mapping
    # (e.g. `map`, `unpack_pattern`, `rawtext_name`, `map_columname_to`).
    def build_field_mappings(column, baseline_column)
      baseline_mappings = Array(baseline_column['mappings'])
      as_pairs(fetch(column, :mappings)).filter_map do |key, field_mapping|
        next if fetch(field_mapping, :field).blank?

        build_field_mapping(field_mapping, baseline_mappings[key.to_i] || {}).merge(array_option(field_mapping)).compact
      end
    end

    def build_field_mapping(field_mapping, baseline_fm)
      baseline_fm.merge(
        {
          'field' => fetch(field_mapping, :field),
          'format' => fetch(field_mapping, :format).presence,
          'time' => truthy?(fetch(field_mapping, :time)) || nil,
          'clean' => fetch(field_mapping, :clean).presence&.to_sym,
          'match' => fetch(field_mapping, :match).presence,
          'daysafter' => fetch(field_mapping, :daysafter).presence,
          'priority' => fetch(field_mapping, :priority).presence&.to_i
        },
        join_options(field_mapping),
        zip_options(field_mapping),
        { 'replace' => patch_replace(fetch(field_mapping, :replace), baseline_fm['replace']) }
      ).compact
    end

    # Whether to join at all is decided by `order`.
    def join_options(field_mapping)
      order = fetch(field_mapping, :order).presence
      {
        'order' => order&.to_i,
        # Not blank?-guarded: a join separator can legitimately be a single space, which
        # ActiveSupport treats as blank.
        'join' => (order ? fetch(field_mapping, :join).to_s : nil),
        'compact' => (order && truthy?(fetch(field_mapping, :keep_blank_values)) ? false : nil)
      }
    end

    def zip_options(field_mapping)
      zip_order = fetch(field_mapping, :zip_order).presence
      { 'zip_order' => zip_order&.to_i, 'split_char' => (zip_order ? fetch(field_mapping, :split_char).presence : nil) }
    end

    # A baseline `replace` the rows can't show (see .replace_to_form), or rows sent back unchanged, keep it as written.
    def patch_replace(rows, baseline_replace)
      baseline_rules = replace_to_form(baseline_replace)
      return baseline_replace if baseline_rules.nil?

      rules = as_pairs(rows).map { |_key, row| %w[from to match].index_with { |key| fetch(row, key.to_sym).to_s } }
      rules.reject! { |rule| rule['from'].empty? }
      return baseline_replace if rules == baseline_rules

      patterns = rules.map { |rule| replace_pattern(rule['from'], rule['match']) }
      rules.zip(patterns).filter_map { |rule, pattern| { pattern => rule['to'] } if pattern }.presence
    end

    # A bare source (`\AM\z`) or a Ruby literal with flags (`/\AM\z/i`, as Regexp#inspect writes it);
    # nil when it doesn't compile or has a flag other than i, m, x.
    # ponytail: a source that itself starts and ends with `/` reads as a literal; escape it (`\/usr\/`).
    def build_regexp(pattern)
      source, flags = pattern.to_s.match(%r{\A/(.*)/([a-z]*)\z}m)&.captures || [pattern, '']
      return nil if source.blank? || !flags.match?(/\A[imx]*\z/)

      Regexp.new(source, flags.empty? ? nil : flags)
    rescue RegexpError
      nil
    end

    # If the submitted plain-text value is unchanged from what the baseline's own value would
    # itself render into that same form representation, the user hasn't touched this field --
    # keep the baseline's original (possibly richer, e.g. carrying regex flags) value rather than
    # rebuilding a plain approximation of it. If it differs, they've provided a new value, so
    # build fresh from what they typed (necessarily the simpler, form-representable shape).
    def patch_regexp(form_text, baseline_value)
      return baseline_value if form_text.to_s == regexp_source(baseline_value).to_s

      build_regexp(form_text)
    end

    def truthy?(value) = ActiveModel::Type::Boolean.new.cast(value)

    def fetch(hash, key) = hash[key] || hash[key.to_s]

    # Submitted columns/mappings are keyed by their original param index ("0", "2", ...), which
    # `ActionController::Parameters`/Hash preserve in insertion order; a plain Array (e.g. from a
    # test, or a freshly-built form_hash with no gaps) is treated as already being 0, 1, 2, ...
    def as_pairs(value)
      return [] if value.blank?
      return value.each_pair.to_a if value.respond_to?(:each_pair)

      Array(value).each_with_index.map { |v, i| [i.to_s, v] }
    end
  end
end
