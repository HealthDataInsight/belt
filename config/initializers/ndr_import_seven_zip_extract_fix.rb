require "ndr_import/file/seven_zip"

# ponytail: monkeypatch working around a real bug in ndr_import 11.5.0's SevenZip file handler.
# rubyzip's Zip::File#extract(entry, dest_path) takes an exact destination *file* path, but
# seven-zip's SevenZipRuby::Reader#extract(index, dir) always takes a destination *directory* --
# the entry's own basename gets appended inside it. ndr_import's SevenZip#unzip_entries copies
# the Zip handler's code shape and passes it an exact file path anyway, so the real file ends up
# one directory level too deep (".../source.csv/source.csv" instead of ".../source.csv"), and
# every caller that reads the yielded path as a file breaks.
#
# Delete this file once ndr_import ships a fix upstream and the Gemfile is bumped past it -- the
# fix below is the confirmed upstream patch, so a future ndr_import#unzip_entries should be an
# exact match.
module NdrImport
  module File
    class SevenZip
      private

      def unzip_entries(zipfile, destination, &block)
        SevenZipRuby::Reader.open(zipfile, password: @password) do |szr|
          szr.entries.each do |entry|
            # SECURE: TPG 2018-11-21: The path is stripped from the zipfile entry when extracted
            basename = ::File.basename(entry.path)
            next unless entry.file? && basename.match(@pattern)

            unzipped_filename = destination.join(basename)
            szr.extract([ entry ], destination)

            unzipped_files(unzipped_filename, &block)
          end
        end
      end
    end
  end
end
