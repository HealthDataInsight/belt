# ndr_import's Zip/SevenZip handlers extract whatever an archive declares, and re-enter
# Registry.files on every extracted file, so a small dropped archive could fill the disk
# (decompression bomb) or nest archives until the stack overflows. Before extracting, this checks
# the archive against the caller's 'max_extracted_bytes' option (if given), using each entry's
# declared size -- rubyzip refuses an entry that inflates past its declared size, and 7z decodes to
# its header's size -- and refuses any archive nested deeper than MAX_DEPTH.
module NdrImportExtractionLimits
  MAX_DEPTH = 3

  private

  def unzip_entries(zipfile, destination, &)
    check_extraction_limits!(zipfile)
    super
  end

  # ndr_import's own, but tells the nested handler how deep it is
  def unzipped_files(unzipped_filename, &)
    NdrImport::File::Registry.files(unzipped_filename, @options.merge('archive_depth' => archive_depth + 1)).each(&)
  end

  def archive_depth = @options.fetch('archive_depth', 1)

  def check_extraction_limits!(zipfile)
    raise SourceUnpacker::LimitExceeded, "it nests archives more than #{MAX_DEPTH} deep" if archive_depth > MAX_DEPTH

    max_bytes = @options['max_extracted_bytes']
    return unless max_bytes && declared_size(zipfile) > max_bytes

    raise SourceUnpacker::LimitExceeded,
          "it unpacks to over #{ActiveSupport::NumberHelper.number_to_human_size(max_bytes)}"
  end

  # Zip hands unzip_entries an open ::Zip::File, SevenZip a plain IO (rewound for its own read)
  def declared_size(zipfile)
    return zipfile.entries.sum(&:size) if zipfile.is_a?(::Zip::File)

    size = nil
    SevenZipRuby::Reader.open(zipfile, password: @password) { |szr| size = szr.entries.sum { |entry| entry.size.to_i } }
    size
  ensure
    zipfile.rewind if zipfile.respond_to?(:rewind)
  end
end

Rails.application.config.to_prepare do
  NdrImport::File::Zip.prepend(NdrImportExtractionLimits)
  NdrImport::File::SevenZip.prepend(NdrImportExtractionLimits)
end
