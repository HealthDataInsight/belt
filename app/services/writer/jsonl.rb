module Writer
  # One JSON object per row, keyed by column; a list is a JSON array.
  class Jsonl
    def initialize(path, columns, _lists)
      @columns = columns
      @file = File.new(path, 'w')
    end

    def push(row) = @file << "#{@columns.zip(row).to_h.to_json}\n"

    delegate :close, to: :@file
  end
end
