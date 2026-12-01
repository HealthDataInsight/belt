# ndr_import 11.8.0's File::SevenZip extracts each entry under its raw archive path, so a "../"
# or absolute entry name is written outside the unzip_path (zip-slip). SafePath can't catch it:
# the gem's own SafePath checks are on the destination directory, not on what the extractor
# writes under it. Refusing such entries here covers every 7z, including one nested in a zip.
# ponytail: local override, drop once fixed upstream in ndr_import.
module NdrImportSevenZipEntryCheck
  private

  def unzip_entries(zipfile, destination, &)
    SevenZipRuby::Reader.open(zipfile, password: @password) do |szr|
      szr.entries.each do |entry|
        path = Pathname(entry.path)
        next unless path.absolute? || path.each_filename.include?("..")

        raise "archive entry #{entry.path.inspect} points outside the archive"
      end
    end
    zipfile.rewind
    super
  end
end

Rails.application.config.to_prepare do
  NdrImport::File::SevenZip.prepend(NdrImportSevenZipEntryCheck)
end
