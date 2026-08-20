class MappingsController < ApplicationController
  DEFAULT_SOURCE = <<~CSV
    NHS Number,Surname,Forename,Date of Birth
    111 111 1111,RG9l,Jane,04/07/1985
    987-654-3210,U21pdGg=,John,23/12/1990
    2345678909,Rm9zc2ls,Naomi,17/11/1978
  CSV

  DEFAULT_MAPPING = {
    "klass" => "Patient",
    "header_lines" => 1,
    "columns" => [
      { "column" => "NHS Number", "mappings" => [{ "field" => "nhsnumber", "clean" => "nhsnumber" }] },
      { "column" => "Surname", "decode_base64" => true, "mappings" => [{ "field" => "full_name", "order" => 2, "join" => " " }] },
      { "column" => "Forename", "mappings" => [{ "field" => "full_name", "order" => 1, "join" => " " }] },
      { "column" => "Date of Birth", "mappings" => [{ "field" => "date_of_birth", "format" => "dd/mm/yyyy" }] }
    ]
  }.freeze

  # Every named cleaning strategy ndr_import's String#clean supports (ndr_support gem).
  CLEAN_METHODS = %w[
    nhsnumber postcode get_postcode lpi gender sex sex_c name ethniccategory
    code code_icd icd code_opcs hospitalnumber xmlsafe make_xml_safe roman5
    tnmcategory strip upcase itself log10
  ].freeze

  def show
    @source = DEFAULT_SOURCE
    @mapping = DEFAULT_MAPPING
    @delimiter = ","
    @result = run_preview(@source, @mapping, @delimiter)
  end

  def preview
    @source = params[:source].to_s
    @delimiter = params[:delimiter].presence || ","
    @result = run_preview(@source, build_mapping(mapping_params), @delimiter)

    render partial: "output"
  end

  private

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
end
