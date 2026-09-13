# Reads a source file as plain text, unpacking it first if it's a zip/7z archive. Shared by
# MappingsController#unpack (a browser-dropped file, held only in memory) and the transform:run
# rake task (a real file already on disk) -- both just need bytes + a filename in, plain text out.
#
# Runs archives through NdrImport::File::Registry -- the same Zip/SevenZip handlers the real
# ndr_import pipeline uses -- rather than hand-rolling extraction. Registry.files auto-detects the
# format from the extension and extracts to a per-call directory under the "dropped_files" SafePath
# space (config/filesystem_paths.yml); NdrImport::File::Base requires every path it touches to be a
# real SafePath, hence building one even for a file that's already sitting on disk.
class SourceUnpacker
  SPACE = "dropped_files"
  ARCHIVE_EXTENSIONS = %w[.zip .7z].freeze

  # ponytail: picks the first extracted file; add an entry picker if users need to choose among
  # several files in one archive. Password-protected archives aren't supported by the underlying
  # handlers and will raise or return garbage.
  def self.read(path)
    return File.read(path) unless ARCHIVE_EXTENSIONS.include?(File.extname(path.to_s).downcase)

    unpack(File.basename(path), File.binread(path))
  end

  def self.unpack(filename, bytes)
    request_dir = SafePath.new(SPACE).join(SecureRandom.hex(8))
    FileUtils.mkdir_p(SafeFile.safepath_to_string(request_dir))

    input_path = request_dir.join(filename)
    File.binwrite(SafeFile.safepath_to_string(input_path), bytes)

    extracted = NdrImport::File::Registry.files(input_path, "unzip_path" => request_dir.join("unzipped")).first
    raise "archive has no files in it" unless extracted

    SafeFile.read(extracted)
  ensure
    FileUtils.remove_entry(SafeFile.safepath_to_string(request_dir), true) if request_dir
  end
end
