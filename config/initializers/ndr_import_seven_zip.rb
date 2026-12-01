# ndr_import 11.8.0's File::SevenZip extracts each entry at its raw archive path, so a "../" or
# absolute entry name is written outside the unzip_path (zip-slip). This backports the fix made in
# ndr_import (not yet released): before anything is extracted, every entry is checked against a
# SafePath whose root is narrowed to the extraction folder, raising SecurityError on a bad one.
# Checking in the handler covers every 7z, including one nested in a zip.
# ponytail: local override, drop once belt is on an ndr_import release with the fix.
module NdrImportSevenZipEntryCheck
  private

  def unzip_entries(zipfile, destination, &)
    SevenZipRuby::Reader.open(zipfile, password: @password) do |szr|
      jail = extraction_jail(destination)
      szr.entries.each { |entry| verify_entry_path!(jail, destination, entry) }
    end
    zipfile.rewind
    super
  end

  # A SafePath whose root is the extraction folder, not the whole path space
  def extraction_jail(destination)
    space_root = SafePath.new(destination.path_space).to_s
    SafePath.new(destination.path_space, Pathname(destination.to_s).relative_path_from(space_root).to_s)
  end

  # Raises SecurityError if the entry would be extracted outside destination
  def verify_entry_path!(jail, destination, entry)
    path = File.expand_path(entry.path, destination)
    jail.path = path

    # Stopgap: SafePath#verify is a bare prefix match, so also block sibling folders like
    # "<destination>evil/". Remove once https://github.com/NHSDigital/ndr_support/issues/78 is fixed.
    return if path.start_with?(destination.to_s + File::SEPARATOR)

    raise SecurityError, "7zip entry #{entry.path.inspect} would be extracted outside #{destination}"
  end
end

Rails.application.config.to_prepare do
  NdrImport::File::SevenZip.prepend(NdrImportSevenZipEntryCheck)
end
