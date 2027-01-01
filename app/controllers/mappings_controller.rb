# The mapping editor: shows a source/mapping pair, re-runs the preview as either pane changes, and
# accepts dropped source files.
class MappingsController < ApplicationController
  EXAMPLES_DIR = Rails.root.join('examples')

  # The row-limit controls (next to the Source/Captured tabs) default to this -- matches their
  # own HTML `selected` options, so a fresh drop and a manual reset-to-default agree.
  DEFAULT_SAMPLE_MODE = 'top-50'.freeze

  # Every named cleaning strategy ndr_import's String#clean supports (ndr_support gem).
  CLEAN_METHODS = %w[
    nhsnumber postcode get_postcode lpi gender sex sex_c name ethniccategory
    code code_icd icd code_opcs hospitalnumber xmlsafe make_xml_safe roman5
    tnmcategory strip upcase itself log10
  ].freeze

  # The delimiter select's options. Compared as they are: a tab counts as blank.
  DELIMITERS = { 'Comma' => ',', 'Tab' => "\t", 'Pipe' => '|', 'Semicolon' => ';' }.freeze

  # The form fields #mapping_params accepts. `columns` and `mappings` arrive as index-keyed hashes
  # ({ "0" => {...} }), which `expect` only accepts through its double-bracket array-of-hashes form.
  MAPPING_PARAMS = [
    :mapping_type, :klass, :header_lines,
    :start_line_pattern, :end_line_pattern, :start_in_a_record, :end_in_a_record, :xml_record_xpath,
    :row_identifier, :shared_klass, :metadata_klass,
    { columns: [[
      :column, :standard_mapping, :klass, :do_not_capture, :decode_base64, :decode_word_doc,
      :non_tabular_lines_from, :non_tabular_lines_to, :non_tabular_capture, :unpack_pattern,
      :xml_relative_path, :xml_attribute, :xml_klass_section,
      { mappings: [[
        :field, :clean, :format, :time, :match, :daysafter, :priority,
        :order, :join, :keep_blank_values, :zip_order, :split_char, :array, :array_part,
        { replace: [%i[from match to]] }
      ]] }
    ]] }
  ].freeze

  def show
    @examples = example_names
    # Take the name from the directory listing, not params, so only shipped examples are read
    @example = @examples.find { |name| name == params[:example] }
    if @example
      @source = File.read(Dir[EXAMPLES_DIR.join("#{@example}.*")].find { |path| !path.end_with?('.yml') })
      # Show the file's own bytes verbatim -- e.g. non-tabular examples are shipped as a real,
      # `!ruby/object:`-tagged NdrImport::NonTabular::Table, which is exactly what you'd want to
      # copy back out for real use. This "pristine view" only survives untouched: switching to
      # the Form tab (even without editing anything) re-derives the YAML from the form fields,
      # which can't represent everything a hand-authored mapping file can (see NdrImportMapping).
      @mapping_yaml = File.read(EXAMPLES_DIR.join("#{@example}.yml"))
      @mapping = NdrImportMapping.to_form_hash(load_mapping(@example))
    else
      @source = ''
      @mapping_yaml = YAML.dump('columns' => [])
      @mapping = NdrImportMapping.to_form_hash('columns' => [])
    end
    @delimiter = ','
    @active_tab = 'form'
    @yaml_error = nil
    @result = nil
  end

  def preview
    @source = params[:source].to_s
    @delimiter = DELIMITERS.value?(params[:delimiter]) ? params[:delimiter] : ','
    @active_tab = params[:active_tab] == 'yaml' ? 'yaml' : 'form'
    @output_klass = params[:output_klass].to_s
    assign_mapping
    draft_mapping
    @invalid_replace_patterns = invalid_replace_patterns

    @result = run_preview(@source, @mapping, @delimiter)

    respond_to do |format|
      format.turbo_stream
      format.html { render partial: 'output' }
    end
  end

  # Dropped onto the source panel by the source-dropzone Stimulus controller. Unpacks .zip/.7z
  # archives server-side (the browser can't unzip on its own); either way, the full text is
  # cached to a per-session tmp file (#source_cache_path) so later re-samples (#source_sample)
  # never need to see the whole file again, and only a bounded initial sample is sent back --
  # a raw 100MB drop landing whole in the textarea/DOM is what grinds the tab to a halt.
  def source_upload
    file = params[:file]
    # Missing, or a plain form field (file=x) rather than an upload
    return render plain: 'Drop a file to upload.', status: :bad_request unless file.respond_to?(:original_filename)

    text = SourceUnpacker.read_upload(file)
    # Dropped files arrive as raw (often ASCII-8BIT-tagged) bytes -- real-world exports are
    # frequently Windows-1252/Latin-1, not UTF-8, and everything downstream (caching to a file,
    # rendering as the response body, the source textarea itself) assumes valid UTF-8. Scrub
    # rather than transcode from a guessed source encoding: simple, and only touches the rare
    # non-ASCII byte that wouldn't round-trip anyway.
    text = text.force_encoding(Encoding::UTF_8).scrub('')
    cache_source(text)

    render plain: SourceSampler.call(text: text, mode: DEFAULT_SAMPLE_MODE)
  rescue SourceUnpacker::LimitExceeded => e
    render plain: "Couldn't read #{file.original_filename}: #{e.message}.", status: :content_too_large
  # SecurityError isn't a StandardError; ndr_import raises it for archive entries that would
  # extract outside the scratch dir. Its message (like Errno's) carries absolute server paths, so
  # it's only logged; the client gets a fixed message.
  rescue StandardError, SecurityError => e
    logger.warn("source_upload failed: #{e.class}: #{e.message}")
    render plain: "Couldn't read #{file.original_filename}: check it's a readable text file, zip or 7z.",
           status: :unprocessable_content
  end

  # Re-samples the file most recently cached by #source_upload -- called whenever the row-limit
  # dropdown next to the Source/Captured tabs changes.
  def source_sample
    render plain: SourceSampler.call(text: read_cached_source, mode: params[:mode])
  # The cache is gone (tmp cleared, restart, new session): say so rather than send back an empty
  # sample the client would mistake for a genuinely empty file and drop over the source pane.
  rescue Errno::ENOENT
    render plain: 'The dropped file is no longer cached; drop it again to re-sample.', status: :not_found
  end

  private

  # Both panes always submit together, so params[:mapping_yaml] is the mapping as it stood
  # before this request -- the baseline NdrImportMapping.build patches form edits onto, so
  # that whatever the form has no field for (object tags, canonical_name, a RegexpRange,
  # regex flags, ...) survives a form-tab save untouched instead of being silently dropped.
  def assign_mapping
    @yaml_error = nil
    baseline = parse_yaml_mapping(params[:mapping_yaml])
    @yaml_error = nil if @active_tab == 'form'

    if @active_tab == 'yaml' && baseline
      @mapping = baseline
      @mapping_yaml = params[:mapping_yaml].to_s
    else
      @mapping, keys = NdrImportMapping.build_with_keys(mapping_params, baseline:, keys: params[:baseline_keys])
      # Only while the form keeps the keys it submitted: the YAML tab's response renders it afresh.
      @baseline_keys = keys if @active_tab == 'form'
      @mapping_yaml = @active_tab == 'yaml' ? params[:mapping_yaml].to_s : YAML.dump(@mapping)
    end
  end

  # Regular-expression replace values the form sent that don't compile, which FormPatching leaves
  # out of the mapping, so the form can mark them invalid (see invalid_replace_controller.js).
  def invalid_replace_patterns
    patterns = replace_rows.filter_map { |row| row[:from].presence if row[:match] == 'regexp' }
    patterns.reject { |pattern| NdrImportMapping.build_regexp(pattern) }.uniq
  end

  def replace_rows
    Array(mapping_params[:columns]&.values).flat_map do |column|
      Array(column[:mappings]&.values).flat_map { |field_mapping| Array(field_mapping[:replace]&.values) }
    end
  end

  # A file was just dropped onto an empty mapping (see source_dropzone_controller.js): propose a
  # first draft from the column data. Both panes get resynced from it (preview.turbo_stream.erb).
  def draft_mapping
    return unless params[:draft_mapping].present? && Array(@mapping['columns']).blank?
    return if @source.bytesize > MappingPreview::MAX_SOURCE_BYTES

    @drafted = (draft = MappingDraft.call(source: @source, delimiter: @delimiter)).present?
    @mapping = draft if @drafted
    @mapping_yaml = YAML.dump(@mapping) if @drafted
    @baseline_keys = nil if @drafted
  end

  # ponytail: one cache file per session, overwritten on every new drop; nothing proactively
  # deletes it (same as any other tmp file) -- fine for a local prototyping tool, add a sweep if
  # this ever runs multi-tenant long-term.
  # Written aside then renamed into place, so a concurrent #source_sample never reads a half-written file.
  def cache_source(text)
    path = SafeFile.safepath_to_string(source_cache_path)
    tmp = "#{path}.#{SecureRandom.hex(8)}.tmp"
    File.write(tmp, text)
    File.rename(tmp, path)
  ensure
    FileUtils.rm_f(tmp) if tmp
  end

  def read_cached_source
    SafeFile.read(source_cache_path)
  end

  def source_cache_path
    token = session[:source_token] ||= SecureRandom.hex(16)
    path = SafePath.new(SourceUnpacker::SPACE).join("source_cache-#{token}.txt")
    FileUtils.mkdir_p(File.dirname(SafeFile.safepath_to_string(path)))
    path
  end

  def run_preview(source, mapping, delimiter)
    MappingPreview.call(source: source, mapping: mapping, delimiter: delimiter)
  end

  def mapping_params
    return {} unless params[:mapping]

    params.expect(mapping: MAPPING_PARAMS)
  end

  # Example stem, e.g. "01_basic_csv" for "01_basic_csv.yml" + its source "01_basic_csv.csv".
  def example_names
    Dir.glob(EXAMPLES_DIR.join('*.yml')).map { |path| File.basename(path, '.yml') }.sort
  end

  # Example YAMLs are trusted fixtures shipped with the app, not user input, so it's fine to
  # load the real Regexp/Range/NdrImport::NonTabular::Table objects some of them contain --
  # YAML.safe_load rejects those by default.
  def load_mapping(example)
    NdrImportMapping.normalize(YAML.unsafe_load_file(EXAMPLES_DIR.join("#{example}.yml")))
  end

  # Parses YAML submitted from the YAML tab. Unlike the trusted example fixtures above, this is
  # live user input, so permitted_classes is a closed, explicit list rather than plain unsafe
  # loading: Symbol/Regexp/Range/RegexpRange are simple value objects safe to allocate directly;
  # NdrImport::Table/FixedWidth::Table/NonTabular::Table/Xml::Table are included too so pasting in a real,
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
        NdrImport::Table, NdrImport::FixedWidth::Table, NdrImport::NonTabular::Table, NdrImport::Xml::Table
      ]
    )
    normalized = NdrImportMapping.normalize(parsed)
    return nil unless normalized.is_a?(Hash)

    normalized
  rescue Psych::Exception, RegexpError => e
    @yaml_error = "Invalid YAML: #{e.message}"
    nil
  end
end
