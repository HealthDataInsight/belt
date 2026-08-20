class MappingsController < ApplicationController
  EXAMPLES_DIR = Rails.root.join("examples")

  # Every named cleaning strategy ndr_import's String#clean supports (ndr_support gem).
  CLEAN_METHODS = %w[
    nhsnumber postcode get_postcode lpi gender sex sex_c name ethniccategory
    code code_icd icd code_opcs hospitalnumber xmlsafe make_xml_safe roman5
    tnmcategory strip upcase itself log10
  ].freeze

  def show
    @examples = example_names
    @example = params[:example].presence_in(@examples) || @examples.first
    @source = @example ? File.read(EXAMPLES_DIR.join("#{@example}.txt")) : ""
    @mapping = @example ? load_mapping(@example) : { "columns" => [] }
    @delimiter = ","
    @result = run_preview(@source, @mapping, @delimiter)
  end

  def preview
    @source = params[:source].to_s
    @delimiter = params[:delimiter].presence || ","
    @result = run_preview(@source, resolved_mapping, @delimiter)

    render partial: "output"
  end

  private

  # Non-tabular examples have no editable form fields (see the "non_tabular_mapping" partial),
  # so their mapping is always the fixed one loaded from disk; tabular ones stay fully editable
  # via mapping_params, same as a mapping with no example loaded at all.
  def resolved_mapping
    example = params[:example].presence_in(example_names)
    loaded = example && load_mapping(example)
    loaded.is_a?(NdrImport::Table) ? loaded : build_mapping(mapping_params)
  end

  def run_preview(source, mapping, delimiter)
    MappingPreview.call(source: source, mapping: mapping, delimiter: delimiter)
  end

  def mapping_params
    return {} unless params[:mapping]

    params.require(:mapping).permit(
      :klass, :header_lines,
      columns: [:column, :do_not_capture, :decode_base64, :decode_word_doc, mappings: [
        :field, :clean, :format, :time, :match, :daysafter, :validates_presence, :priority, :map,
        :order, :join, :keep_blank_values, :zip_order, :split_char
      ]]
    )
  end

  # Column/field-mapping fields are submitted as `columns[3][mappings][1][field]`, so removed and
  # newly-added rows leave gaps in the indices — permit keeps that as a Hash keyed by those index
  # strings rather than a real Array, so `.values` is how we get the rows back in form order.
  def build_mapping(raw)
    {
      "klass" => raw[:klass],
      "header_lines" => raw[:header_lines],
      "columns" => as_list(raw[:columns]).filter_map do |column|
        next if column[:column].blank?

        {
          "column" => column[:column],
          "do_not_capture" => column[:do_not_capture],
          "decode_base64" => column[:decode_base64],
          "decode_word_doc" => column[:decode_word_doc],
          "mappings" => as_list(column[:mappings]).select { |fm| fm[:field].present? }
        }
      end
    }
  end

  def as_list(value)
    return [] if value.blank?

    value.respond_to?(:values) ? value.values : Array(value)
  end

  # Example basename, e.g. "01_simple.csv" for "01_simple.csv.txt" + "01_simple.csv.yml".
  def example_names
    Dir.glob(EXAMPLES_DIR.join("*.txt")).map { |path| File.basename(path, ".txt") }.sort
  end

  # Example YAMLs are trusted fixtures shipped with the app, not user input, so it's fine to
  # load the real Regexp/Range/NdrImport::NonTabular::Table objects some of them contain --
  # YAML.safe_load rejects those. A non-tabular mapping serializes as an array of ndr_import
  # table objects; a tabular one is a plain columns Hash for the builder form.
  def load_mapping(example)
    loaded = YAML.unsafe_load_file(EXAMPLES_DIR.join("#{example}.yml"))
    loaded.is_a?(Array) ? loaded.first : loaded
  end
end
