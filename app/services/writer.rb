# Writes one output file for Import, a row at a time: Writer::Csv, Writer::Jsonl or Writer::Parquet,
# by FORMAT. Each is opened with the file's path, its columns, and which of them hold lists, with their parts (see
# Import), takes each row's values in column order with #push, and finishes the file with #close.
module Writer
  FORMATS = { 'csv' => Csv, 'jsonl' => Jsonl, 'parquet' => Parquet }.freeze
end
