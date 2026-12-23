require 'ndr_import/universal_importer_helper'

# Reads every file in a source (every entry of a .zip/.7z) and every table or sheet in each file,
# picking a mapping for each by its filename_pattern/tablename_pattern -- ndr_import's own
# UniversalImporterHelper#extract, as ndr_parquet uses -- and remembers what it read and skipped,
# which extract itself doesn't say.
class SourceExtractor
  include NdrImport::UniversalImporterHelper

  attr_reader :unzip_path, :current_input

  def initialize(table_mappings, unzip_path)
    @table_mappings = table_mappings
    @unzip_path = unzip_path
    @misses = []
  end

  # extract yields only the mapping, so this remembers the file and table it was last picked for.
  def get_table_mapping(filename, tablename)
    super.tap do |mapping|
      input = { 'file' => File.basename(filename), 'table' => tablename }
      mapping ? @current_input = input.merge('mapping' => @table_mappings.index(mapping)) : @misses |= [input]
    end
  end

  # The files and tables extract skipped for want of a mapping. extract also asks for a mapping
  # for each file as a whole (table nil), which isn't a skip if the file's own tables were asked for.
  def skipped
    @misses.reject do |miss|
      miss['table'].nil? && @misses.any? { |other| other['file'] == miss['file'] && other['table'] }
    end
  end

  # An XML table with a metadata_klass reads each file's metadata before its records.
  def yield_tables_and_their_content(filename, tables)
    return enum_for(:yield_tables_and_their_content, filename, tables) unless block_given?

    super do |mapping, content|
      mapping.read_metadata(filename) if mapping.try(:metadata_klass)
      yield mapping, content
    end
  end

  # ndr_import adds :filename by inserting it into each row; an XML table is given it instead,
  # with its :xmlns.
  def filename_augmented_rows(table, rows, filename)
    return super unless table.is_a?(NdrImportMapping::XmlTable)

    table.filename = File.basename(filename)
    table.xmlns = NdrImportMapping::XmlMetadata.namespace(filename)
    rows
  end

  def get_notifier(_total_records) = nil

  # Not needed without a notifier, and it would read a CSV source an extra time (with wc -l).
  def record_total(_filename, _table_content) = nil
end
