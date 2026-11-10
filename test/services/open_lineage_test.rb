require 'test_helper'

class OpenLineageTest < ActiveSupport::TestCase
  teardown { ENV.delete('OPENLINEAGE_URL') }

  test 'column lineage for a tabular mapping marks fields IDENTITY or TRANSFORMATION from their options' do
    output = event_for('01_simple.csv.yml')['outputs'].sole
    lineage = output.dig('facets', 'columnLineage', 'fields')

    assert_equal '/tmp/out.csv', output['name']
    assert_equal({ 'name' => 'file', 'uri' => 'file:///' }, output.dig('facets', 'dataSource').slice('name', 'uri'))
    assert_equal %w[Surname Forename], lineage.dig('full_name', 'inputFields').pluck('field')
    assert_equal [{ 'type' => 'DIRECT', 'subtype' => 'TRANSFORMATION', 'description' => 'clean: :nhsnumber' }],
                 lineage.dig('nhsnumber', 'inputFields', 0, 'transformations')
  end

  test 'a non-tabular source is one content pseudo field that every field is captured from' do
    event = event_for('03_non_tabular.txt.yml')
    lineage = event['outputs'].sole.dig('facets', 'columnLineage', 'fields')
    surname = lineage.dig('surname', 'inputFields').sole

    assert_equal ['content'], event['inputs'].sole.dig('facets', 'schema', 'fields').pluck('name')
    assert_equal ['content'], lineage.values.flat_map { |field| field['inputFields'] }.pluck('field').uniq
    # surname comes via standard_mapping, which cleans it; servicereportidentifier is only captured.
    assert_equal [{ 'type' => 'DIRECT', 'subtype' => 'TRANSFORMATION',
                    'description' => 'capture lines 0 with /\A.{15}([^\,]*)\,/, clean: :name' }],
                 surname['transformations']
    assert_equal 'IDENTITY', lineage.dig('servicereportidentifier', 'inputFields', 0, 'transformations', 0, 'subtype')
  end

  test '.run posts START then COMPLETE, or FAIL when the block raises' do
    events = capture_posts(4) do |url|
      ENV['OPENLINEAGE_URL'] = url
      OpenLineage.run(import_for) { :done }
      assert_raises(RuntimeError) { OpenLineage.run(import_for) { raise 'boom' } }
    end

    assert_equal %w[START COMPLETE START FAIL], events.pluck('eventType')
    assert_equal 'boom', events.last.dig('run', 'facets', 'errorMessage', 'message')
  end

  private

  def import_for(example = '01_simple.csv.yml')
    Import.new(Rails.root.join('examples', example), 'source.csv', '/tmp/out.csv')
  end

  def event_for(example)
    OpenLineage.new(import_for(example)).event('START')
  end

  # A throwaway HTTP server that answers COUNT POSTs with 201, returning their JSON bodies.
  def capture_posts(count)
    server = TCPServer.new('127.0.0.1', 0)
    bodies = Thread.new do
      Array.new(count) do
        socket = server.accept
        length = 0
        while (line = socket.gets) != "\r\n"
          length = line.split(':').last.to_i if line.downcase.start_with?('content-length')
        end
        body = socket.read(length)
        socket.write("HTTP/1.1 201 Created\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
        socket.close
        JSON.parse(body)
      end
    end
    yield "http://127.0.0.1:#{server.addr[1]}/"
    bodies.join(5)&.value || flunk("expected #{count} POSTs")
  ensure
    server&.close
  end
end
