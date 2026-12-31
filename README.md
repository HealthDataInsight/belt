<h1 align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="public/belt-wordmark-dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="public/belt-wordmark.svg">
    <img alt="belt" src="public/belt-wordmark.svg" width="298" height="80">
  </picture>
</h1>

<p align="center">Extract. Load. Transform.</p>

A tool by [HDI](https://healthdatainsight.org.uk) for building [ndr_import](https://github.com/NHSDigital/ndr_import) mapping files against
real source data: preview them interactively in the browser, or run a real import from the
CLI as a step in an orchestration tool.

<!-- Way of Working: Main Badge Holder Start -->
![Way of Working Badge](https://img.shields.io/badge/Way_of_Working-v2.0.1-%238169e3?labelColor=black)
<!-- Way of Working: Additional Badge Holder Start -->
<!-- Way of Working: Badge Holder End -->

## Running the prototyper

The prototyper is the browser app: pick or drop in a source file on one side, edit the mapping
(as a form or raw YAML) on the other, and the preview re-runs as either side changes.

With Ruby installed (the version pinned in `.mise.toml`; `mise install` sets it up if you use
[mise](https://mise.jdx.dev)):

```sh
bin/setup   # installs gems, then starts bin/dev
```

Or with Docker, no local Ruby needed:

```sh
docker compose up --build
```

Either way, open <http://localhost:3000> (set `PORT` to use a different port). Choose one of the
bundled examples to see a working source/mapping pair, or drop in your own source file; if the
mapping is empty, belt drafts a first one from the file's columns. To add an example, put a
source with its real extension (e.g. `NAME.csv`) and a matching `NAME.yml` mapping in [`examples/`](examples).

The prototyper has no authentication and is meant to run on your own machine. Don't deploy it
where others can reach it, especially if you're loading real patient data.

## Running an import from the CLI

The same mapping engine the browser preview uses is also available as a plain CLI command, for
running a real import as a step in an orchestration tool (Dagster, etc.):

```sh
docker build -t app .

docker run --rm -v /path/to/data:/data -e SECRET_KEY_BASE_DUMMY=1 \
  app bin/import /data/mapping.yml /data/source.csv /data/out csv
```

`bin/import MAPPING SOURCE OUTPUT_DIR FORMAT [DELIMITER]` reads `SOURCE` (every file in it if it's a
`.zip`/`.7z` archive), runs it through `MAPPING`, and streams the result into `OUTPUT_DIR` (created
if missing) as `FORMAT`: `csv`, `jsonl` or `parquet`. Any other `FORMAT` is an error. Parquet
columns are nullable strings, the same as the CSV, except that an `array: true` field (and its
column's raw value) is a nullable `list<string>`, and a list of records is a nullable
`list<struct<…>>` of strings. `SOURCE` is read once, whatever the format.
A CSV cell can't hold a list, so `csv` refuses a mapping with an `array` field.

`MAPPING` is a list of tables, as in ndr_import's own mapping files. A file with one table (as the
prototyper exports) is a list of one. Each file, and each table or sheet in a file, is read with the
first table whose `filename_pattern` and `tablename_pattern` match it. A table with no patterns
matches every file and every sheet of a workbook. `bin/import` skips a file or sheet that no table
matches, and lists it on stderr and in the manifest. `DELIMITER` is used only for a table with no
`delimiter` of its own.
`SOURCE`'s format is auto-detected from its extension via `NdrImport::File::Registry`
-- CSV, delimited, fixed-width/non-tabular text, Excel, Word, PDF and more, whatever ndr_import
itself supports -- rather than assuming plain CSV/text. XML is the exception: ndr_import reads an XML
file only for a table that says which element is a record, so give the mapping an `xml_record_xpath`
(`format: xml_table` is then filled in for you), or pick the XML mapping type in the prototyper.

An XML element that repeats within a record lands as one list on that record's row, mapped and raw,
when its field has `array: true` ("Collect repeats into a list" in the prototyper). Inside a repeated
section, give the column a `klass_section` and the list lands on each section's row instead.
`examples/05_xml_arrays.yml` has both. ndr_import's own `xml_cell` settings for repeats (`multiple`,
`build_new_record`) are filled in to suit, and a column that sets one itself keeps it.

A repeating element with more than one part lands as one list of records instead, one record per
element. A part is any value read within the element: an attribute, its text, or a child element.
Map each part with its own column, all giving the same field, each with `array: { part: <name> }`
("as part" in the prototyper). A part an element doesn't have is `null`, and a record can have as
many lists as it has repeating elements. Given this book, whose authors have a role (an attribute)
and a name (the text), and whose categories have an id and a name (child elements):

```xml
<Book>
  <Title>Book Two</Title>
  <Author role="writer">Cat</Author>
  <Author>Dan</Author>
  <Category><Id>1</Id><Name>Fiction</Name></Category>
  <Category><Id>3</Id><Name>Science Fiction</Name></Category>
</Book>
```

this mapping (`examples/06_xml_list_of_records.yml`):

```yaml
- klass: Book
  xml_record_xpath: Book
  columns:
    - column: Title
      mappings: [{ field: title }]
    - column: Author
      xml_cell: { attribute: role }
      mappings: [{ field: author, array: { part: role } }]
    - column: Author
      mappings: [{ field: author, array: { part: name } }]
    - column: Id
      xml_cell: { relative_path: Category }
      mappings: [{ field: category, array: { part: id } }]
    - column: Name
      xml_cell: { relative_path: Category }
      mappings: [{ field: category, array: { part: name } }]
```

writes:

```json
{
  "title": "Book Two",
  "author": [{"role": "writer", "name": "Cat"}, {"role": null, "name": "Dan"}],
  "category": [{"id": "1", "name": "Fiction"}, {"id": "3", "name": "Science Fiction"}]
}
```

The raw file keeps each source column's own values: `author` as records too, as both its columns
are `Author`, and a category's `id` and `name` as lists of their own.

A record's parts can't fall out of step, and one `unnest` (DuckDB) or `explode` (Spark) gives a row
per author:

```sql
SELECT title, a.role, a.name FROM (SELECT title, unnest(author) AS a FROM book);
```

A record writes no row for a klass it has no element for. To give every klass's rows the record's
id, put the id on a klass of its own (one klass, not numbered `#1`, `#2`) and name it the table's
`shared_klass`: that klass is written once per record, and its fields are copied into every other klass's rows, each repeat of a section
included. `row_identifier` works for XML too: `index` is the record's place in its file, and `uuid`
is a UUIDv7 (ndr_import gives other tables a v4). With a `shared_klass`, it's one per record, on every
klass's rows. `examples/05_xml_arrays.yml` uses a `shared_klass`, and `examples/07_xml_row_identifier.yml`
links each book to its chapters with `row_identifier: uuid`, as neither has an id of its own.

A file header (or anything else outside the records) can be mapped like a record, on a klass
named as the table's `metadata_klass`. It's read once per file, records left out, and written as
one row per file, even when the file has no records. With one, `xml_record_xpath` must start with the
name of the element that is, or holds, a record (`Record`, `Records/Record`), not a wildcard, `//` or
a predicate.

Two virtual columns give every klass the file it came from: `:filename`, its name, and `:xmlns`, its
root element's namespace URI (which release of a standard it follows, say). `replace` can trim it.

Output files are named the way ndr_parquet names them, two per klass, whatever the format:

```text
OUTPUT_DIR/<source>.<klass>.mapped.<format>   # the mapped fields
OUTPUT_DIR/<source>.<klass>.raw.<format>      # the source values before mapping
```

`<source>` is `SOURCE`'s file name without its extension (an archive's own name), and `<klass>`
is the snake_cased klass, with namespaces flattened: `ABC_June.xlsm` with klasses `PathologyKlass`
and `Rtds::TreatmentKlass` gives `ABC_June.pathology_klass.mapped.csv`,
`ABC_June.pathology_klass.raw.csv`, `ABC_June.rtds_treatment_klass.mapped.csv` and
`ABC_June.rtds_treatment_klass.raw.csv`. Raw columns are keyed by `rawtext_name` or the downcased
source column name, as in ndr_parquet. Every `#n` instance of a klass (`PathologyKlass#1`,
`PathologyKlass#2`), and every file and table that maps to a klass, goes in that klass's files. A
klass with no records gets no files, and an existing file with the same name is overwritten.

A klass's columns come from the mapping, not the data: every field mapped to that klass, in mapping
order. A field that is blank in every row still gets an empty column. A record field that isn't in
the mapping (for example, the raw value of a column given as a regular expression with no
`rawtext_name`) stops the import.

When it finishes, `bin/import` prints a JSON manifest of the files it wrote to stdout (warnings go
to stderr, so stdout is safe to parse):

```json
{
  "source": "/data/source.csv",
  "mapping": "/data/mapping.yml",
  "format": "csv",
  "inputs": [
    { "file": "source.csv", "table": null, "mapping": 0, "row_count": 120 }
  ],
  "skipped": [],
  "files": [
    { "path": "/data/out/source.patient.mapped.csv", "klass": "Patient", "kind": "mapped",
      "total_rows": 120, "columns": ["nhsnumber", "sex"] },
    { "path": "/data/out/source.patient.raw.csv", "klass": "Patient", "kind": "raw",
      "total_rows": 120, "columns": ["nhs number", "sex"] }
  ],
  "lineage": null,
  "row_count": 120,
  "versions": { "ndr_import": "11.7.0", "ruby": "4.0.9" }
}
```

`inputs` lists each file and table read (`table` is the sheet name, or `null` for a file with one
table), the index of its table in `MAPPING`, and its record count. `skipped` lists each file and
table that no table in `MAPPING` matches. `lineage` is the path of the sqlglot lineage file, or
`null` unless `BELT_LINEAGE` includes `sqlglot` (see [Lineage](#lineage)).

On failure it exits non-zero with the message on stderr and prints no manifest. A file written
before the failure may be left behind, so only trust files listed in a manifest. Under Dagster
Pipes, the materialization metadata carries the same `files` list, `row_count` (the total) and
`row_count.<klass>` (the count for each klass).

The image runs in `RAILS_ENV=production` by default, which requires a secret key even for this
command -- pass either `SECRET_KEY_BASE_DUMMY=1` (as above) or a real `RAILS_MASTER_KEY`.

## Lineage

`bin/import` can report column-level lineage, worked out from the mapping alone: for each output field,
which source column(s) feed it. Nothing is reported unless `BELT_LINEAGE` lists it: `sqlglot`,
`openlineage`, or both (`BELT_LINEAGE=sqlglot,openlineage`). From Airflow, set it in the operator's `env`.
An unknown value fails the import before anything is written.

### OpenLineage

With `openlineage` in `BELT_LINEAGE`, `bin/import` posts [OpenLineage](https://openlineage.io)
`START`/`COMPLETE`/`FAIL` events to the `/api/v1/lineage` endpoint of `OPENLINEAGE_URL` (e.g.
`http://marquez:5000`), which must then be set. `OPENLINEAGE_URL` alone sends nothing, so one inherited
from the caller's environment (an Airflow worker's own OpenLineage setup, say) doesn't turn it on. The
events carry column-level lineage worked out from the mapping. For each output field, they
record which source column(s) feed it, and whether it passes through unchanged (`IDENTITY`) or is
changed by the mapping (`TRANSFORMATION`, e.g. `clean: :nhsnumber`). Non-tabular sources have no real
columns, so every field comes from one `content` pseudo field, and its transformation description
starts with the lines and pattern it's captured with. Datasets are named as the OpenLineage
[naming spec](https://openlineage.io/docs/spec/naming) says for local files: namespace `file`, name the
path. `OPENLINEAGE_NAMESPACE` sets the job namespace (default `belt`), and `OPENLINEAGE_API_KEY` is
sent as a bearer token on every request, so use an `https://` URL unless the backend is on a trusted
network. As with the official Python client, `OPENLINEAGE_ENDPOINT` (default
`api/v1/lineage`) is resolved against `OPENLINEAGE_URL`, so a backend under a path prefix needs a
trailing slash (`http://host/marquez/`) or the prefix in `OPENLINEAGE_ENDPOINT`. If the lineage
backend can't be reached, the import only warns; it doesn't fail.

To try it locally, clone [Marquez](https://github.com/ilum-cloud/marquez) and run
`./docker/up.sh --api-port 9000 --api-admin-port 9001 --web-port 3001 --detach` (ports moved off
macOS's reserved 5000, and off belt's 3000), then import with `BELT_LINEAGE=openlineage OPENLINEAGE_URL=http://localhost:9000`
and browse the lineage at `http://localhost:3001`. Marquez's UI shows one namespace at a time, so
switch it to `file` to list the datasets. It also only reads the deprecated field-level
`transformationType`, which belt doesn't send, so it won't show `IDENTITY`/`TRANSFORMATION`.


### sqlglot

With `sqlglot` in `BELT_LINEAGE`, `bin/import` writes `OUTPUT_DIR/<source>.lineage.json` next to the
files it wrote, for [sqlglot](https://sqlglot.com/sqlglot/lineage.html) to trace. The manifest's
`lineage` gives its path (it's `null` otherwise). The file maps a table name to SQL for each mapped file
written:

```json
{
  "belt.trust_a.patient": "SELECT BELT_TRANSFORM(\"NHS No\", 'clean: :nhsnumber') AS \"nhsnumber\", \"Surname\" AS \"surname\" FROM belt_source.pathology.trust_a"
}
```

Each entry defines one klass's mapped file as a `SELECT` that reads the mapping's source columns the
way the mapping reads them. Both ends are logical table names, never file paths, so the lineage is the
same whatever the output format, wherever the files end up, and whichever engine reads them:

- `belt.<mapping>.<klass>` is the mapped file, e.g. `belt.trust_a.patient`.
- `belt_source.<data type>.<mapping>` is what the mapping reads, e.g. `belt_source.pathology.trust_a`.

`<mapping>` is the mapping's file name, and `<data type>` its `canonical_name` (or, without one, its file
name). Tables are per mapping: every run of one mapping gives the same SQL, whatever source file it read,
and submitters with different mappings get different tables. Name parts are lowercased to `[a-z0-9_]`,
and only one that starts with a digit needs quotes.

Give mappings for one kind of data the same `canonical_name` (e.g. `pathology` for `trust_a.yml` and
`trust_b.yml`), so their sources sit under one data type, e.g. `belt_source.pathology.trust_a`. Without
one, the data type is the mapping's own name, e.g. `belt_source.trust_a.trust_a`.

Point each name at its files in your engine, then query by name. In DuckDB:

```sql
ATTACH ':memory:' AS belt;
CREATE SCHEMA belt.trust_a;
CREATE VIEW belt.trust_a.patient AS FROM read_parquet('/data/out/trust_a/*.patient.mapped.parquet');
```

Other engines work the same way. Spark, for example, would need a catalog called `belt` with a
`trust_a.patient` table over the files. For a single run, the lineage file is sqlglot's `sources` as it
stands:

```python
import json, sqlglot
from sqlglot.lineage import lineage

lineage_file = json.load(open("/data/out/trust_a/rxa_nov.lineage.json"))
sources = {table: sqlglot.parse_one(sql) for table, sql in lineage_file.items()}
node = lineage("nhs", "SELECT nhsnumber AS nhs FROM belt.trust_a.patient",
               schema=None, sources=sources, dialect="duckdb")
[n.name for n in node.walk() if not n.downstream]  # ['trust_a."nhs no"']
```

For many runs, merge every lineage file into one, e.g. as an Airflow task after the imports. Two files
only share a table if they ran the same mapping, so they have the same SQL. Different SQL for one table
means its mapping changed between runs, so fail rather than pick one:

```python
import glob

merged = {}
for path in glob.glob("/data/out/**/*.lineage.json", recursive=True):
    for table, sql in json.load(open(path)).items():
        if merged.setdefault(table, sql) != sql:
            raise ValueError(f"{table} has two definitions: did its mapping change?")
json.dump(merged, open("/data/out/lineage.json", "w"), indent=2)
```

Combining submitters into one table is then your own SQL's job (silver, in a medallion layout), and
sqlglot traces that SQL too. Add its definitions to the same `sources`:

```python
sources = {table: sqlglot.parse_one(sql) for table, sql in json.load(open("/data/out/lineage.json")).items()}
sources["silver.pathology.patient"] = sqlglot.parse_one(
    "SELECT nhsnumber, surname, NULL AS date_of_birth FROM belt.trust_a.patient "
    "UNION ALL SELECT nhsnumber, NULL, date_of_birth FROM belt.trust_b.patient", dialect="duckdb")
node = lineage("nhsnumber", "SELECT nhsnumber FROM silver.pathology.patient",
               schema=None, sources=sources, dialect="duckdb")
[n.name for n in node.walk() if not n.downstream]  # ['trust_a."nhs no"', 'trust_b."nhs"']
```

This is column lineage only: it says which source columns feed a field, not which file a row came from.
Keeping track of that is up to whatever merges the files.

Mapping options aren't SQL, so a field the mapping changes is an opaque
`BELT_TRANSFORM(column, 'options')` call, a field fed by several columns is `BELT_MERGE(...)`, and
`row_identifier` is `BELT_GENERATED()`: sqlglot only needs to know which columns each one reads.
Parse the queries with `sqlglot.parse_one(sql)` (sqlglot's default dialect), not your query's
dialect, which may read `"` or `\` differently. A non-tabular source has one `content` column that
every field is captured from. Raw files get no lineage.

## Software Bill of Materials (SBOM)

`bin/sbom` generates a CycloneDX SBOM for the production image this repo
builds (resolved from `docker-compose.yml` via `docker compose config`), and
`bin/sbom-scan` adds a HIGH/CRITICAL CVE triage report. Both use
[Trivy](https://trivy.dev) run as a container, so no local install is needed.
The Trivy image is pinned by tag and digest in `Dockerfile.trivy`, which
Dependabot bumps; that container gets the Docker socket, so it must never
float on a mutable tag.

```sh
bin/sbom       # CycloneDX SBOM → sbom/ (gitignored)
bin/sbom-scan  # HIGH/CRITICAL CVE report → sbom/ (report-only, never fails)
```

Output lands in the gitignored `sbom/` directory, plus an `*.digest.txt`
recording the exact `sha256:` image digest scanned — the tag is mutable, so
the digest is what pins reproducibility.
`.github/workflows/sbom.yml` regenerates these weekly (and on manual
re-run) and uploads them as artifacts (90-day retention). See
[SECURITY.md](SECURITY.md) for how this fits with `bin/bundler-audit` and
`bin/brakeman`.

## Contributing

Contributions are welcome. Please read the [Code of Conduct](CODE_OF_CONDUCT.md) first, and
report security issues privately as described in [SECURITY.md](SECURITY.md), not in a public
issue.

1. Fork the repo and create a branch off `main`.
2. Make your change, adding or updating tests under `test/`.
3. Run `bin/ci` and make sure it passes. It runs RuboCop, the bundler-audit, importmap and
   Brakeman security checks, and the Rails tests.
4. Add a line under `[Unreleased]` in [CHANGELOG.md](CHANGELOG.md).
5. Open a pull request against `main` and fill in the template, including the **AI
   Contribution** section.

Record significant design decisions as a decision record in [`docs/decisions`](docs/decisions).
How we work (linting, versioning, changelog and PR conventions) is written up in
[`docs/way_of_working`](docs/way_of_working).

## Licence

belt is released under the [MIT License](LICENSE).
