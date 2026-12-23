module Writer
  # A CSV cell can't hold a list, so Import refuses array: true fields for CSV before any writing.
  class Csv
    def initialize(path, columns, _lists)
      @csv = CSV.open(path, 'w').tap { |file| file << columns }
    end

    def push(row) = @csv << row

    delegate :close, to: :@csv
  end
end
