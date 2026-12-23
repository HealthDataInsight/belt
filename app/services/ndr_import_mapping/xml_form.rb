class NdrImportMapping
  # The XML-only parts of translating between the form and a mapping (see FormPatching): a column's
  # xml_cell -- where its value sits in a record -- as the form's fields and back, and the XML
  # table options a mapping switched to another type has to lose.
  #
  # Extended into NdrImportMapping, so these are its class methods.
  module XmlForm
    def xml_cell_to_form(cell)
      cell.to_h.slice('relative_path', 'attribute', 'klass_section').transform_keys { |key| "xml_#{key}" }
    end

    # Keeps whatever else the baseline cell has; nil once it has nothing left.
    def patch_xml_cell(column, baseline_cell)
      baseline_cell.to_h.merge('relative_path' => fetch(column, :xml_relative_path).presence,
                               'attribute' => fetch(column, :xml_attribute).presence,
                               'klass_section' => fetch(column, :xml_klass_section).presence).compact.presence
    end

    # array (config/initializers/ndr_import_xml_arrays.rb): { part: <name> } given a part, which
    # implies a list; otherwise true, only written when ticked.
    def array_option(field_mapping)
      part = fetch(field_mapping, :array_part).to_s.strip.presence
      { 'array' => part ? { 'part' => part } : truthy?(fetch(field_mapping, :array)) || nil }
    end

    def xml_table_options(raw) = %w[shared_klass metadata_klass].index_with { fetch(raw, _1).presence }

    # Left on a mapping switched to another type, they'd still make ndr_import read it as XML.
    def drop_xml_options!(baseline)
      baseline.except!(*NdrImport::Xml::Table::XML_OPTIONS, 'shared_klass', 'metadata_klass')
      baseline.delete('format') if baseline['format'] == 'xml_table'
    end
  end
end
