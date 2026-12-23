module Lineage
  # Column-level lineage as SQL for sqlglot to trace (https://sqlglot.com/sqlglot/lineage.html): one
  # SELECT per klass's mapped file (from Fields), reading the mapping's source columns as the mapping reads them.
  # Both ends are logical names, never paths, so the lineage is the same whichever engine reads the files
  # and wherever they are:
  #
  #   belt.<mapping>.<klass>            the mapped file, e.g. belt.trust_a.patient
  #   belt_source.<data type>.<mapping> what the mapping reads, e.g. belt_source.pathology.trust_a
  #
  # <mapping> is the mapping's file name and <data type> its canonical_name (else its file name). Tables
  # are per mapping, so every run of one mapping gives the same SQL, whatever source file it read, and
  # different Trusts' mappings never share a table: combining them is for the SQL downstream.
  #
  # The mapping's transformations aren't SQL, so each is an opaque BELT_TRANSFORM(column, 'options')
  # call, several columns feeding one field are BELT_MERGE(...), and a field no source column feeds
  # (row_identifier) is BELT_GENERATED(). sqlglot only needs to know which columns each field reads.
  # Generated in sqlglot's default dialect: parse it with that (sqlglot.parse_one(sql)), not the dialect
  # of the downstream query, which may read "..." or a backslash differently.
  class Sqlglot
    # {klass => [table name, SQL]} for every klass IMPORT can write, from the mapping alone.
    def self.queries(import)
      fields = Fields.new(import).outputs
      mapping = name_part(File.basename(import.mapping_path.to_s, '.*'))
      source = "belt_source.#{name_part(import.job_name)}.#{mapping}"
      import.schema.to_h do |klass, kinds|
        [klass, ["belt.#{mapping}.#{name_part(klass.underscore)}",
                 query(source, kinds['mapped'], fields.fetch([klass, 'mapped'], {}))]]
      end
    end

    def self.query(from, columns, fields)
      selects = columns.map { |column| "#{expression(fields[column])} AS #{identifier(column)}" }
      "SELECT #{selects.join(', ')} FROM #{from}"
    end

    def self.expression(inputs)
      return 'BELT_GENERATED()' if inputs.blank?

      expressions = inputs.map do |input|
        column = identifier(input['field'])
        description = input['transformations'].first['description']
        description ? "BELT_TRANSFORM(#{column}, '#{description.gsub("'", "''")}')" : column
      end
      expressions.one? ? expressions.first : "BELT_MERGE(#{expressions.join(', ')})"
    end

    # One part of a table name, as a downstream query can write it unquoted: lowercase, [a-z0-9_]. Only
    # a leading digit still needs quotes. ponytail: a reserved word (a klass called Order) isn't quoted.
    def self.name_part(name)
      part = name.to_s.downcase.gsub(/\W/, '_')
      part.match?(/\A\d/) ? identifier(part) : part
    end

    def self.identifier(name)
      %("#{name.gsub('"', '""')}")
    end
  end
end
