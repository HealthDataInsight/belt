require 'test_helper'

class SourceSamplerTest < ActiveSupport::TestCase
  SOURCE = (['H'] + (1..10).map(&:to_s)).join("\n")

  LONG_SOURCE = (['H'] + (1..60).map(&:to_s)).join("\n")
  DEFAULT_SAMPLE = (['H'] + (1..50).map(&:to_s)).join("\n")

  test 'falls back to the default sample for an unrecognised mode' do
    ['all', '', nil, ['top-5'], 'top-5 '].each do |mode|
      assert_equal DEFAULT_SAMPLE, SourceSampler.call(text: LONG_SOURCE, mode: mode)
    end
  end

  test 'keeps the header plus the top N rows' do
    assert_equal "H\n1\n2\n3", SourceSampler.call(text: SOURCE, mode: 'top-3')
  end

  test 'keeps the header plus the bottom N rows' do
    assert_equal "H\n8\n9\n10", SourceSampler.call(text: SOURCE, mode: 'bottom-3')
  end

  test 'keeps the header plus N random rows, in original order' do
    result = SourceSampler.call(text: SOURCE, mode: 'random-3').split("\n")

    assert_equal 'H', result.first
    assert_equal 4, result.length
    assert_equal(result, result.sort_by { |row| row == 'H' ? -1 : row.to_i })
  end

  test 'asking for more rows than exist just returns them all' do
    assert_equal SOURCE, SourceSampler.call(text: SOURCE, mode: 'top-100')
  end

  test 'a row count too big for a C long falls back to the default sample' do
    %w[top bottom random].each do |kind|
      assert_equal DEFAULT_SAMPLE, SourceSampler.call(text: LONG_SOURCE, mode: "#{kind}-99999999999999999999")
      assert_equal DEFAULT_SAMPLE, SourceSampler.call(text: LONG_SOURCE, mode: "#{kind}-#{'9' * 1_000_000}")
    end
  end

  test 'preserves a trailing newline' do
    assert_equal "H\n1\n2\n3\n", SourceSampler.call(text: "#{SOURCE}\n", mode: 'top-3')
  end

  test "doesn't add a trailing newline that wasn't there" do
    assert_equal "H\n1\n2\n3", SourceSampler.call(text: SOURCE, mode: 'top-3')
  end

  test 'samples CR-only and CRLF sources, keeping their line endings' do
    ["\r", "\r\n"].each do |newline|
      text = "#{SOURCE.gsub("\n", newline)}#{newline}"

      assert_equal "H#{newline}1#{newline}2#{newline}", SourceSampler.call(text: text, mode: 'top-2')
    end
  end

  test 'caps the sample at MAX_BYTES however few lines it has' do
    # a single line, cut mid-way through a two-byte character
    result = SourceSampler.call(text: "x#{'é' * SourceSampler::MAX_BYTES}", mode: 'top-3')

    assert_equal SourceSampler::MAX_BYTES - 1, result.bytesize
    assert_predicate result, :valid_encoding?
  end

  test 'samples an XML source by record, keeping it a whole document' do
    xml = "<?xml version=\"1.0\"?>\n<root>\n#{(1..10).map { |i| "  <r><a>#{i}</a></r>\n" }.join}</root>\n"

    sample = Nokogiri::XML(SourceSampler.call(text: xml, mode: 'bottom-3'))

    assert_equal %w[8 9 10], sample.root.xpath('r/a').map(&:text)
  end
end
