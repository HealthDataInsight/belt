class Import
  # Writes one Parquet file for Import. Every column is a nullable string, same as CSV, except a list
  # column (an array: true field, or its column's raw value), which is a nullable list<string>.
  #
  # Parquet.write_rows pulls its rows, so it runs in a thread of its own, fed from Import's one pass
  # over the source through a bounded queue.
  class ParquetWriter
    # A writer as Import#open_writer returns it: [push(row), close], row being the columns' values.
    def self.open(...) = new(...).to_a

    def initialize(path, columns, lists)
      @list = columns.map { lists.include?(_1) }
      schema = columns.zip(@list).map { |column, list| { column => list ? 'list<string>' : 'string' } }
      @queue = SizedQueue.new(1000)
      @thread = Thread.new do
        rows = Enumerator.new { |yielder| while (row = @queue.pop) do yielder << row end }
        Parquet.write_rows(rows, schema: schema, write_to: path)
      ensure
        @queue.close # so a failed writer stops the pass instead of blocking it
      end
      @thread.report_on_exception = false
    end

    def to_a = [method(:push), method(:close)]

    def push(row)
      @queue << row.zip(@list).map { |value, list| cell(value, list) }
    end

    def close
      @queue.close
      @thread.value
    end

    private

    def cell(value, list)
      return if value.nil?

      list ? Array(value).map(&:to_s) : value.to_s
    end
  end
end
