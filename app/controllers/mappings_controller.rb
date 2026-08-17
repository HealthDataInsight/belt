class MappingsController < ApplicationController
  DEFAULT_SOURCE = <<~CSV
    NHS Number,Forename,Surname,Date of Birth
    123 456 7890,Jane,Doe,04/07/1985
    9876543210,John,Smith,23/12/1990
    4567891230,Naomi,Fossil,17/11/1978
  CSV

  DEFAULT_MAPPING = <<~YAML
    klass: Patient
    header_lines: 1
    columns:
      - column: NHS Number
        mappings:
          - field: nhsnumber
            clean: :nhsnumber
      - column: Forename
        mappings:
          - field: forenames
      - column: Surname
        mappings:
          - field: surname
      - column: Date of Birth
        mappings:
          - field: date_of_birth
            format: dd/mm/yyyy
  YAML

  def show
    @source = DEFAULT_SOURCE
    @mapping_yaml = DEFAULT_MAPPING
    @delimiter = ","
    @result = run_preview(@source, @mapping_yaml, @delimiter)
  end

  def preview
    @source = params[:source].to_s
    @mapping_yaml = params[:mapping_yaml].to_s
    @delimiter = params[:delimiter].presence || ","
    @result = run_preview(@source, @mapping_yaml, @delimiter)

    render partial: "output"
  end

  private

  def run_preview(source, mapping_yaml, delimiter)
    MappingPreview.call(source: source, mapping_yaml: mapping_yaml, delimiter: delimiter)
  end
end
