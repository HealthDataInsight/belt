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

  # ponytail: picks the first extracted file; add an entry picker if users need to choose among
  # several files in one archive. Password-protected archives aren't supported by the underlying
  # handlers and will raise or return garbage.
  def self.read(path)
    return File.read(path) unless ARCHIVE_EXTENSIONS.include?(File.extname(path.to_s).downcase)

    unpack(File.basename(path), File.binread(path))
  end

  def self.unpack(filename, bytes)
    scratch_dir do |dir|
      input_path = dir.join(filename)
      File.binwrite(SafeFile.safepath_to_string(input_path), bytes)

      SafeFile.read(extract_first_file(input_path, dir))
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

  def self.extract_first_file(input_path, request_dir)
    reject_unsafe_7z_entries!(input_path) if File.extname(input_path.to_s).casecmp?('.7z')
    extracted = NdrImport::File::Registry.files(input_path, 'unzip_path' => request_dir.join('unzipped')).first
    raise 'archive has no files in it' unless extracted

    extracted
  end

  # NdrImport::File::SevenZip extracts each entry under its raw archive path, so a "../" or
  # absolute entry name would be written outside the scratch dir. SafePath#join can't catch this:
  # it only checks the result stays under the whole "dropped_files" root, and joins absolute paths
  # beneath it rather than outside it as the extractor does. (The Zip handler extracts by basename.)
  def self.reject_unsafe_7z_entries!(input_path)
    File.open(SafeFile.safepath_to_string(input_path), 'rb') do |file|
      SevenZipRuby::Reader.open(file) do |szr|
        szr.entries.each do |entry|
          path = Pathname(entry.path)
          next unless path.absolute? || path.each_filename.include?('..')

          raise "archive entry #{entry.path.inspect} points outside the archive"
        end
      end
    end
  end
end
