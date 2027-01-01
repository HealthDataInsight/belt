class NdrImportMapping
  # Matches the form's rows to the baseline's columns and field mappings across requests. The form
  # keeps each row's param key when another is removed, but the mapping built from it closes the
  # gap, so positions in that mapping (the next request's baseline) aren't the form's keys.
  #
  # Included in FormPatching, whose build_keyed it uses.
  module FormKeys
    def build(raw, baseline: {}) = build_with_keys(raw, baseline: baseline).first

    # .build's mapping, and the param keys its columns were submitted under, each with its field
    # mappings' keys: { "0" => "0", "2" => "0,1" }. Give them back as +keys+ when this mapping is the
    # baseline. Without +keys+, a baseline's keys are its positions, as in a form rendered from it.
    def build_with_keys(raw, baseline: {}, keys: nil)
      baseline = baseline.is_a?(Hash) ? baseline.dup : {}
      baseline['columns'] = baseline_by_key(baseline['columns'], keys) if baseline['columns']
      built = build_keyed(raw, baseline)
      columns = built['columns'].values.map do |column|
        column['mappings'] ? column.merge('mappings' => column['mappings'].values) : column
      end
      [built.merge('columns' => columns), built['columns'].transform_values { _1['mappings'].to_h.keys.join(',') }]
    end

    def baseline_by_key(columns, keys)
      keys = as_pairs(keys).to_h { |key, field_keys| [key, field_keys.to_s.split(',')] }.presence
      by_key(columns, keys&.keys).to_h do |key, column|
        [key, column&.merge('mappings' => by_key(column['mappings'], keys&.fetch(key)))]
      end
    end

    def by_key(list, keys)
      list = Array(list)
      (keys || list.each_index.map(&:to_s)).zip(list).to_h
    end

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
