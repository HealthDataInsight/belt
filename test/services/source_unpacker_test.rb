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

  test 'refuses a 7z entry that would be extracted outside the scratch dir' do
    escaped = Rails.root.join('tmp/zip_slip_test.txt')
    io = StringIO.new(+'')
    SevenZipRuby::Writer.open(io) { |szr| szr.add_data('pwned', '../../../../zip_slip_test.txt') }

    assert_raises(RuntimeError) { SourceUnpacker.unpack('evil.7z', io.string) }
    assert_not File.exist?(escaped)
  ensure
    FileUtils.rm_f(escaped)
  end

  test 'refuses a 7z nested in a zip whose entry would be extracted outside the scratch dir' do
    escaped = Rails.root.join('tmp/zip_slip_test.txt')
    io = StringIO.new(+'')
    SevenZipRuby::Writer.open(io) { |szr| szr.add_data('pwned', '../../../../zip_slip_test.txt') }
    zip = Zip::OutputStream.write_buffer do |out|
      out.put_next_entry('inner.7z')
      out.write(io.string)
    end

    assert_raises(RuntimeError) { SourceUnpacker.unpack('evil.zip', zip.string) }
    assert_not File.exist?(escaped)
  ensure
    FileUtils.rm_f(escaped)
  end

  test "raises when the archive can't be unpacked" do
    Tempfile.create(['not_a_zip', '.zip']) do |file|
      file.write('not a zip file')
      file.flush

      assert_raises(StandardError) { SourceUnpacker.read(file.path) }
    end
  end
end
