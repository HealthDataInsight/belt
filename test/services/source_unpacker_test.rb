require 'test_helper'

class SourceUnpackerTest < ActiveSupport::TestCase
  test "reads a plain file's contents verbatim" do
    Tempfile.create(['source', '.csv']) do |file|
      file.write("A,B\n1,2\n")
      file.flush

      assert_equal "A,B\n1,2\n", SourceUnpacker.read(file.path)
    end
  end

  test "unpacks a zip file's first entry" do
    path = Rails.root.join('test/fixtures/files/source.zip')

    assert_equal "A,B\n1,2\n", SourceUnpacker.read(path)
  end

  test "unpacks a 7z file's first entry" do
    path = Rails.root.join('test/fixtures/files/source.7z')

    assert_equal "A,B\n1,2\n", SourceUnpacker.read(path)
  end

  # The scratch dir is tmp/dropped_files/<hex>/unzipped/<HHMMSSLLL>, so four "../" reach tmp/
  test 'refuses a 7z entry that would be extracted outside the scratch dir' do
    unsafe_file = Rails.root.join('tmp/unsafe.txt')

    assert_raises(SecurityError) { SourceUnpacker.unpack('evil.7z', seven_zip('../../../../unsafe.txt')) }
    assert_not File.exist?(unsafe_file)
  ensure
    FileUtils.rm_f(unsafe_file)
  end

  test 'refuses a 7z entry with an absolute path' do
    unsafe_file = Rails.root.join('tmp/unsafe_absolute.txt')

    assert_raises(SecurityError) { SourceUnpacker.unpack('evil.7z', seven_zip(unsafe_file.to_s)) }
    assert_not File.exist?(unsafe_file)
  ensure
    FileUtils.rm_f(unsafe_file)
  end

  test 'refuses a 7z entry that would be extracted into a sibling of the scratch dir' do
    travel_to Time.current.change(hour: 12, min: 0, sec: 0, usec: 0) do
      assert_raises(SecurityError) do
        SourceUnpacker.unpack('evil.7z', seven_zip('../120000000evil/unsafe.txt'))
      end
    end
  end

  # The 7z entry check isn't involved here: this is ndr_support's own check, fixed in 5.12.0
  test 'SafePath refuses a sibling folder whose name starts with its root' do
    space = SafePath.new(SourceUnpacker::SPACE)

    assert_raises(SecurityError) { space.path = "#{space}evil/unsafe.txt" }
  end

  test 'refuses a 7z nested in a zip whose entry would be extracted outside the scratch dir' do
    unsafe_file = Rails.root.join('tmp/unsafe.txt')
    zip = Zip::OutputStream.write_buffer do |out|
      out.put_next_entry('inner.7z')
      out.write(seven_zip('../../../../unsafe.txt'))
    end

    assert_raises(SecurityError) { SourceUnpacker.unpack('evil.zip', zip.string) }
    assert_not File.exist?(unsafe_file)
  ensure
    FileUtils.rm_f(unsafe_file)
  end

  test 'refuses a zip or 7z that declares more than the byte limit, before extracting it' do
    %w[source.zip source.7z].each do |fixture|
      SourceUnpacker.scratch_dir do |dir|
        input_path = dir.join(fixture)
        FileUtils.cp(file_fixture(fixture), SafeFile.safepath_to_string(input_path))

        error = assert_raises(SourceUnpacker::LimitExceeded) do
          SourceUnpacker.extract_first_file(input_path, dir, 'max_extracted_bytes' => 4)
        end
        assert_equal 'it unpacks to over 4 Bytes', error.message
        assert_empty Dir.glob(SafeFile.safepath_to_string(dir.join('unzipped/**/*.csv')))
      end
    end
  end

  test 'refuses a dropped file over the byte limit, before reading it' do
    upload = Rack::Test::UploadedFile.new(file_fixture('source.zip'), 'application/zip')
    upload.define_singleton_method(:read) { raise 'read an oversized upload' }

    stub_const(SourceUnpacker, :MAX_BYTES, upload.size - 1) do
      error = assert_raises(SourceUnpacker::LimitExceeded) { SourceUnpacker.read_upload(upload) }
      assert_match(/\Ait's over /, error.message)
    end
  end

  test 'unpacks archives nested up to the depth limit, and refuses one deeper' do
    allowed = nested_zip(NdrImportExtractionLimits::MAX_DEPTH)

    assert_equal 'A,B', SourceUnpacker.unpack('nested.zip', allowed)
    error = assert_raises(SourceUnpacker::LimitExceeded) { SourceUnpacker.unpack('nested.zip', nested_zip(4)) }
    assert_equal 'it nests archives more than 3 deep', error.message
  end

  test "raises when the archive can't be unpacked" do
    Tempfile.create(['not_a_zip', '.zip']) do |file|
      file.write('not a zip file')
      file.flush

      assert_raises(StandardError) { SourceUnpacker.read(file.path) }
    end
  end

  private

  # A zip holding a zip ... +depth+ zips deep, around one CSV
  def nested_zip(depth)
    depth.times.reduce(['source.csv', 'A,B']) do |(name, data), level|
      zip = Zip::OutputStream.write_buffer do |out|
        out.put_next_entry(name)
        out.write(data)
      end
      ["level#{level}.zip", zip.string]
    end.last
  end

  # A 7z holding one entry; add_item rather than add_data, which refuses absolute names that
  # the 7z format (and a hostile archive) allows
  def seven_zip(entry_name)
    io = StringIO.new(+'')
    SevenZipRuby::Writer.open(io) do |szw|
      szw.send(:add_item, SevenZipRuby::UpdateInfo.buffer(entry_name, 'unsafe', {}))
    end
    io.string
  end
end
