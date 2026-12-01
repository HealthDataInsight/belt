require 'test_helper'

class SourceSamplerTest < ActiveSupport::TestCase
  SOURCE = (['H'] + (1..10).map(&:to_s)).join("\n")

  test 'returns the text unchanged for mode all' do
    assert_equal SOURCE, SourceSampler.call(text: SOURCE, mode: 'all')
  end

  test 'returns the text unchanged for an unrecognised mode' do
    assert_equal SOURCE, SourceSampler.call(text: SOURCE, mode: '')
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

  test 'a row count too big for a C long just returns them all' do
    %w[top bottom random].each do |kind|
      assert_equal SOURCE, SourceSampler.call(text: SOURCE, mode: "#{kind}-99999999999999999999")
      assert_equal SOURCE, SourceSampler.call(text: SOURCE, mode: "#{kind}-#{'9' * 1_000_000}")
    end
  end

  test 'preserves a trailing newline' do
    assert_equal "H\n1\n2\n3\n", SourceSampler.call(text: "#{SOURCE}\n", mode: 'top-3')
  end

  test "doesn't add a trailing newline that wasn't there" do
    assert_equal "H\n1\n2\n3", SourceSampler.call(text: SOURCE, mode: 'top-3')
  end
end
