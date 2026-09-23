# ndr_import's `standard_mapping:` shorthand (used by non-tabular examples for common
# demographic fields) needs the consuming app to say what each name actually maps to.
# `column` is only used as the rawtext key when a mapping doesn't set its own.
Rails.application.config.to_prepare do
  mappings_path = Rails.root.join("config/mappings/standard_mappings.yml")
  NdrImport::StandardMappings.mappings = YAML.safe_load_file(mappings_path, permitted_classes: [ Symbol ])
end
