# ndr_import's `standard_mapping:` shorthand (used by non-tabular examples for common
# demographic fields) needs the consuming app to say what each name actually maps to.
# `column` is only used as the rawtext key when a mapping doesn't set its own.
Rails.application.config.to_prepare do
  mappings_path = Rails.root.join("config/mappings/standard_mappings.yml")
  NdrImport::StandardMappings.mappings = YAML.safe_load_file(mappings_path, permitted_classes: [ Symbol ])
end

# ndr_import 11.7.0's FixedWidth::Table#transform_line breaks on column-level (multi-)klass
# mappings: it reassigns `line` to the first klass's unpacked Array (so the next klass calls
# #unpack on an Array), and unpacks with the *masked* mappings, whose masked-out columns have no
# unpack_pattern (so every later column's offset shifts). Unpacking once with the full columns
# fixes both, and is identical to the gem's behaviour for a single-klass mapping.
# ponytail: local override, drop once fixed upstream in ndr_import.
module NdrImportFixedWidthMultiKlass
  def transform_line(line, index)
    return enum_for(:transform_line, line, index) unless block_given?

    values = fixed_width_columns(line, @columns)
    masked_mappings.each do |klass, klass_mappings|
      fields = mapped_line(values, klass_mappings)
      next if fields[:skip].to_s == "true"

      yield(klass, fields, index)
    end
  end
end

Rails.application.config.to_prepare do
  NdrImport::FixedWidth::Table.prepend(NdrImportFixedWidthMultiKlass)
end
