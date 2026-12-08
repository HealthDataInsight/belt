# Reads a source file as plain text, unpacking it first if it's a zip/7z archive. Shared by
# MappingsController#unpack (a browser-dropped file, held only in memory) and the import:run
# rake task (a real file already on disk).
#
# Runs archives through NdrImport::File::Registry -- the same Zip/SevenZip handlers the real
# ndr_import pipeline uses -- rather than hand-rolling extraction. Registry.files auto-detects the
# format from the extension and extracts to a per-call directory under the "dropped_files" SafePath
# space (config/filesystem_paths.yml); NdrImport::File::Base requires every path it touches to be a
# real SafePath, hence copying a file already sitting on disk into that space rather than handing
# Registry its original (unsandboxed) path directly.
class SourceUnpacker
  SPACE = 'dropped_files'.freeze
  ARCHIVE_EXTENSIONS = %w[.zip .7z].freeze
  # The most a dropped file may be, before and after unpacking -- it's held in memory several
  # times over (read, scrubbed, cached, sampled), so this bounds what one drop can cost.
  MAX_BYTES = 200.megabytes
  # Its message completes "Couldn't read <file>: ...", and never carries a server path.
  class LimitExceeded < StandardError; end

  # ponytail: picks the first extracted file; add an entry picker if users need to choose among
  # several files in one archive. Password-protected archives aren't supported by the underlying
  # handlers and will raise or return garbage.
  def self.read(path)
    return File.read(path) unless ARCHIVE_EXTENSIONS.include?(File.extname(path.to_s).downcase)

    unpack(File.basename(path), File.binread(path))
  end

  # A browser-dropped file (an ActionDispatch::Http::UploadedFile), refused if it's too big.
  def self.read_upload(file)
    if file.size > MAX_BYTES
      raise LimitExceeded, "it's over #{ActiveSupport::NumberHelper.number_to_human_size(MAX_BYTES)}"
    end

    archive?(file.original_filename) ? unpack(file.original_filename, file.read) : file.read
  end

  def self.archive?(filename)
    ARCHIVE_EXTENSIONS.include?(File.extname(filename.to_s).downcase)
  end

  def self.unpack(filename, bytes)
    scratch_dir do |dir|
      input_path = dir.join(filename)
      File.binwrite(SafeFile.safepath_to_string(input_path), bytes)

      SafeFile.read(extract_first_file(input_path, dir, 'max_extracted_bytes' => MAX_BYTES))
    end
  end

  # Resolves +path+, a real file already on disk, to a SafePath NdrImport::File::Registry can
  # read (extracting it first if it's an archive), yielding that path for the duration of the
  # block -- so a caller can stream rows from it before the scratch directory is cleaned up.
  # Copies via IO.copy_stream rather than reading the file into memory, so this stays cheap even
  # for a large SOURCE.
  def self.each_real_path(path)
    scratch_dir do |dir|
      input_path = dir.join(File.basename(path))
      IO.copy_stream(path.to_s, SafeFile.safepath_to_string(input_path))

      archive = ARCHIVE_EXTENSIONS.include?(File.extname(path.to_s).downcase)
      yield(archive ? extract_first_file(input_path, dir) : input_path)
    end
  end

  def self.scratch_dir
    request_dir = SafePath.new(SPACE).join(SecureRandom.hex(8))
    FileUtils.mkdir_p(SafeFile.safepath_to_string(request_dir))

    yield request_dir
  ensure
    FileUtils.remove_entry(SafeFile.safepath_to_string(request_dir), true) if request_dir
  end

  # See config/initializers/ndr_import_extraction_limits.rb for the options' limits.
  def self.extract_first_file(input_path, request_dir, options = {})
    options = options.merge('unzip_path' => request_dir.join('unzipped'))
    extracted = NdrImport::File::Registry.files(input_path, options).first
    raise 'archive has no files in it' unless extracted

    extracted
  end
end
