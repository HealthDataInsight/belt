class MappingsController < ApplicationController
  EXAMPLES_DIR = Rails.root.join("examples")
  DROPPED_FILES_SPACE = "dropped_files"

  # Every named cleaning strategy ndr_import's String#clean supports (ndr_support gem).
  CLEAN_METHODS = %w[
    nhsnumber postcode get_postcode lpi gender sex sex_c name ethniccategory
    code code_icd icd code_opcs hospitalnumber xmlsafe make_xml_safe roman5
    tnmcategory strip upcase itself log10
  ].freeze

  def show
    @examples = example_names
    @example = params[:example].presence_in(@examples)
    if @example
      @source = File.read(EXAMPLES_DIR.join("#{@example}.txt"))
      # Show the file's own bytes verbatim -- e.g. non-tabular examples are shipped as a real,
      # `!ruby/object:`-tagged NdrImport::NonTabular::Table, which is exactly what you'd want to
      # copy back out for real use. This "pristine view" only survives untouched: switching to
      # the Form tab (even without editing anything) re-derives the YAML from the form fields,
      # which can't represent everything a hand-authored mapping file can (see NdrImportMapping).
      @mapping_yaml = File.read(EXAMPLES_DIR.join("#{@example}.yml"))
      @mapping = NdrImportMapping.to_form_hash(load_mapping(@example))
    else
      @source = ""
      @mapping_yaml = YAML.dump("columns" => [])
      @mapping = NdrImportMapping.to_form_hash("columns" => [])
    end
    @delimiter = ","
    @active_tab = "form"
    @yaml_error = nil
    @result = nil
  end

  def preview
    @source = params[:source].to_s
    @delimiter = params[:delimiter].presence || ","
    @active_tab = params[:active_tab] == "yaml" ? "yaml" : "form"
    @yaml_error = nil

    # Both panes always submit together, so params[:mapping_yaml] is the mapping as it stood
    # before this request -- the baseline NdrImportMapping.build patches form edits onto, so
    # that whatever the form has no field for (object tags, canonical_name, a RegexpRange,
    # regex flags, ...) survives a form-tab save untouched instead of being silently dropped.
    baseline = parse_yaml_mapping(params[:mapping_yaml])
    @yaml_error = nil if @active_tab == "form"

    if @active_tab == "yaml" && baseline
      @mapping = baseline
      @mapping_yaml = params[:mapping_yaml].to_s
    else
      @mapping = NdrImportMapping.build(mapping_params, baseline: baseline || {})
      @mapping_yaml = @active_tab == "yaml" ? params[:mapping_yaml].to_s : YAML.dump(@mapping)
    end

    # A file was just dropped onto an empty mapping (see source_dropzone_controller.js): propose a
    # first draft from the column data. Both panes get resynced from it (preview.turbo_stream.erb).
    if params[:draft_mapping].present? && Array(@mapping["columns"]).blank?
      @drafted = (draft = MappingDraft.call(source: @source, delimiter: @delimiter)).present?
      @mapping = draft if @drafted
      @mapping_yaml = YAML.dump(@mapping) if @drafted
    end

    @result = run_preview(@source, @mapping, @delimiter)

    respond_to do |format|
      format.turbo_stream
      format.html { render partial: "output" }
    end
  end

  # Dropped onto the source panel by the source-dropzone Stimulus controller. Plain text files
  # are read client-side (see the controller); this only handles .zip/.7z, which the browser
  # can't unpack itself. Renders the unpacked text directly (not a turbo-stream) -- the JS just
  # drops it straight into the source textarea, same as any other edit.
  def unpack
    file = params.require(:file)
    render plain: unpack_first_entry(file)
  rescue StandardError => e
    render plain: "Couldn't unpack #{file&.original_filename}: #{e.message}", status: :unprocessable_entity
  end

  private

  # Runs the dropped archive through NdrImport::File::Registry -- the same Zip/SevenZip file
  # handlers the real ndr_import pipeline uses -- rather than hand-rolling extraction: the whole
  # point of this app is to demonstrate ndr_import's actual behaviour on real input. Registry.files
  # auto-detects the format from the extension and extracts to a per-request directory under the
  # "dropped_files" SafePath space (config/filesystem_paths.yml); NdrImport::File::Base requires
  # every path it touches to be a real SafePath, hence building one for both the upload and the
  # extraction destination.
  #
  # ponytail: picks the first extracted file; add an entry picker if users need to choose among
  # several files in one archive. Password-protected archives aren't supported by the underlying
  # handlers and will raise or return garbage -- surfaced to the user as an unpack error.
  def unpack_first_entry(file)
    request_dir = SafePath.new(DROPPED_FILES_SPACE).join(SecureRandom.hex(8))
    FileUtils.mkdir_p(SafeFile.safepath_to_string(request_dir))

    input_path = request_dir.join(file.original_filename)
    File.binwrite(SafeFile.safepath_to_string(input_path), file.read)

    extracted = NdrImport::File::Registry.files(input_path, "unzip_path" => request_dir.join("unzipped")).first
    raise "archive has no files in it" unless extracted

    SafeFile.read(extracted)
  ensure
    FileUtils.remove_entry(SafeFile.safepath_to_string(request_dir), true) if request_dir
  end

  def run_preview(source, mapping, delimiter)
    MappingPreview.call(source: source, mapping: mapping, delimiter: delimiter)
  end

  def mapping_params
    return {} unless params[:mapping]

    params.require(:mapping).permit(
      :mapping_type, :klass, :header_lines,
      :start_line_pattern, :end_line_pattern, :start_in_a_record, :end_in_a_record,
      columns: [
        :column, :standard_mapping, :do_not_capture, :decode_base64, :decode_word_doc,
        :non_tabular_lines_from, :non_tabular_lines_to, :non_tabular_capture, :unpack_pattern,
        mappings: [
          :field, :clean, :format, :time, :match, :daysafter, :validates_presence, :priority, :map,
          :order, :join, :keep_blank_values, :zip_order, :split_char
        ]
      ]
    )
  end

  # Example basename, e.g. "01_simple.csv" for "01_simple.csv.txt" + "01_simple.csv.yml".
  def example_names
    Dir.glob(EXAMPLES_DIR.join("*.txt")).map { |path| File.basename(path, ".txt") }.sort
  end

  # Example YAMLs are trusted fixtures shipped with the app, not user input, so it's fine to
  # load the real Regexp/Range/NdrImport::NonTabular::Table objects some of them contain --
  # YAML.safe_load rejects those by default.
  def load_mapping(example)
    normalize_loaded_mapping(YAML.unsafe_load_file(EXAMPLES_DIR.join("#{example}.yml")))
  end

  # Parses YAML submitted from the YAML tab. Unlike the trusted example fixtures above, this is
  # live user input, so permitted_classes is a closed, explicit list rather than plain unsafe
  # loading: Symbol/Regexp/Range/RegexpRange are simple value objects safe to allocate directly;
  # NdrImport::Table/FixedWidth::Table/NonTabular::Table are included too so pasting in a real,
  # `!ruby/object:`-tagged mapping file (like the shipped examples) round-trips. None of these
  # classes define a custom init_with/yaml_initialize, so Psych allocates them and sets their
  # ivars directly -- #initialize (and NonTabular::Table's guarded tablename_pattern= etc) never
  # runs -- and normalize_loaded_mapping only ever reads attribute values off the result, never
  # calls anything on the instance itself, so there's no behavioural code path a crafted YAML
  # could hit.
  def parse_yaml_mapping(yaml_text)
    parsed = YAML.safe_load(
      yaml_text.to_s,
      permitted_classes: [
        Symbol, Regexp, Range, RegexpRange,
        NdrImport::Table, NdrImport::FixedWidth::Table, NdrImport::NonTabular::Table
      ]
    )
    normalized = normalize_loaded_mapping(parsed)
    return nil unless normalized.is_a?(Hash)

    normalized
  rescue Psych::Exception => e
    @yaml_error = "Invalid YAML: #{e.message}"
    nil
  end

  # A loaded/parsed mapping can be a plain Hash, an Array wrapping one (ndr_import mapping files
  # can define more than one table per file; this app only ever uses the first), or a real
  # NdrImport::Table instance (when the YAML used a `!ruby/object:...` tag) -- reduce all three
  # to the same plain "ndr_import shape" Hash the rest of the app deals in, mirroring
  # NdrImport::Table#encode_with (the gem's own instance -> Hash serialisation).
  def normalize_loaded_mapping(loaded)
    loaded = loaded.first if loaded.is_a?(Array)
    loaded.is_a?(NdrImport::Table) ? NdrImportMapping.hash_from_table(loaded) : loaded
  end
end
