module Writer
  # Every column is a nullable string, same as CSV, except a list column (an array field, or its
  # column's raw value): a nullable list<string>, or, given parts, a list<struct> of nullable strings.
  #
  # Parquet.write_rows pulls its rows, so it runs in a thread of its own, fed from the caller's one
  # pass over the source through a bounded queue.
  class Parquet
    def initialize(path, columns, lists)
      @parts = columns.map { lists[_1] }
      schema = schema_for(columns.zip(@parts))
      @queue = SizedQueue.new(1000)
      @thread = Thread.new do
        rows = Enumerator.new { |yielder| while (row = @queue.pop) do yielder << row end }
        ::Parquet.write_rows(rows, schema: schema, write_to: path)
      ensure
        @queue.close # so a failed writer stops the pass instead of blocking it
      end
      @thread.report_on_exception = false
    end

    def push(row)
      @queue << row.zip(@parts).map { |value, parts| cell(value, parts) }
    end

    def close
      @queue.close
      @thread.value
    end

    private

    # parts: nil for a string column, [] for a list of strings, a list of records' fields otherwise.
    def schema_for(columns_and_parts)
      ::Parquet::Schema.define do
        columns_and_parts.each do |column, parts|
          if parts.nil? then field column, :string
          elsif parts.empty? then field column, :list, item: :string
          else field(column, :list, item: :struct) { parts.each { field _1, :string } }
          end
        end
      end
    end

    def cell(value, parts)
      return if value.nil?
      return value.to_s if parts.nil?
      return Array(value).map(&:to_s) if parts.empty?

      Array(value).map { |record| parts.index_with { record[_1]&.to_s } }
    end
  end
end
