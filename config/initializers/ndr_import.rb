# ndr_import's `standard_mapping:` shorthand (used by non-tabular examples for common
# demographic fields) needs the consuming app to say what each name actually maps to.
# `column` is only used as the rawtext key when a mapping doesn't set its own.
NdrImport::StandardMappings.mappings = {
  "surname" => { "column" => "surname", "mappings" => [{ "field" => "surname" }] },
  "forenames" => { "column" => "forenames", "mappings" => [{ "field" => "forenames" }] },
  "sex" => { "column" => "sex", "mappings" => [{ "field" => "sex", "clean" => :sex }] },
  "nhsnumber" => { "column" => "nhsnumber", "mappings" => [{ "field" => "nhsnumber", "clean" => :nhsnumber }] },
  "postcode" => { "column" => "postcode", "mappings" => [{ "field" => "postcode", "clean" => :postcode }] }
}.freeze
