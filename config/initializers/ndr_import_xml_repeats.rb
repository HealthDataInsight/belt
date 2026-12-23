# Two fixes to how ndr_import finds the repeats of an XML element (ndr_import 11.8.0), each of which
# loses or refuses data. Take <Author role="writer">Ann</Author>, repeated in a record:
#
# - Its text never gets a column. ndr_import adds a column for each repeat it finds, but lists an
#   element with attributes by its attributes alone (Xml::Table#mappable_xpaths_from), so Ann is
#   dropped without an error. Its text is listed too now. It's still not an error to leave it
#   unmapped, as it never was, so a mapping that only maps the attribute keeps working.
# - Directly in the record, its attribute matches no column. Author[1]/@role is labelled with a
#   relative_path of "" where its column has none (nil), so ndr_import raises UnmappedXpathError.
# ponytail: local override; propose upstream to ndr_import and drop this once merged.
module NdrImportXmlRepeats
  private

  # Each text straight after its element's attributes, so repeats stay in document order.
  def mappable_xpaths_from(line)
    texts = texts_beside_attributes(line)
    super.chunk_while { |xpath, following| element_of(xpath) == element_of(following) }.flat_map do |xpaths|
      texts.include?(element_of(xpaths.first)) ? xpaths + [element_of(xpaths.first)] : xpaths
    end
  end

  def validate_column_mappings(line)
    missing = unmapped_xpaths(line) - texts_beside_attributes(line)
    raise(NdrImport::Xml::UnmappedXpathError, missing.to_sentence) if missing.any?
  end

  def labelled_xpath_components_from(unmapped_xpath)
    super.tap { |parts| parts[:column_relative_path] = parts[:column_relative_path].presence }
  end

  # Where an element with attributes has text too, the text's xpath, as ndr_import writes xpaths.
  def texts_beside_attributes(line)
    line.xpath('.//*[not(*)][@*][normalize-space()]').map { _1.path.delete_prefix("#{line.path}/") }
  end

  def element_of(xpath) = xpath.sub(%r{/@[^/]+\z}, '')
end

Rails.application.config.to_prepare do
  NdrImport::Xml::Table.prepend(NdrImportXmlRepeats)
end
