<!-- markdownlint-disable-file MD024 -->
# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Security

- 7z archives (including ones inside a zip) with entries that would be extracted outside the scratch folder (`../`, absolute paths or sibling folders) are refused instead of written there. Backports the fix made in ndr_import, checked with SafePath.
- Ruby 4.0.9 (Onigmo regexp fix; ships resolv 0.7.2), crass 1.0.8 and thruster 0.1.27.
- Rails 8.1.4.1, rack 3.2.8, nokogiri 1.19.7, loofah 2.25.3, rails-html-sanitizer 1.7.2, addressable 2.9.2, sqlite3 2.10.2 and msgpack 1.8.7.
- ndr_support 5.12.0, in which SafePath no longer accepts sibling folders of its root.
- pdf-reader 2.17.0 and rubyzip 3.9.0.
- websocket-driver 0.9.2, puma 8.1.3 and net-ssh 8.2.0 (with net-scp 4.2.2 and net-sftp 4.2.0); minimatch 11 under eslint and typescript-eslint; brakeman 8.1.1 (to ensure latest version).
- alex runs on unified-engine 12 (via an npm override, as alex 11.0.1 is the latest release), replacing vulnerable glob 8/10 and minimatch 9 with glob 14 and minimatch 11.
- Docker image upgrades Debian packages at build time.
- Docker image's Ruby base is pinned by digest, so every build of a commit uses the same base.
- SBOM and CVE scans run a digest-pinned Trivy (bumped by Dependabot) instead of `aquasec/trivy:latest`, which runs with the Docker socket mounted.
- GitHub Actions CI runs `bin/ci` on every PR and daily, with cached gems, plus Dependabot version updates.
- MegaLinter CI no longer uses the PAT or leaves a token in the checkout, and only has read access to repository contents.
- MegaLinter (secret scanning and SAST) re-runs on every push to a PR, not only when it is opened.
- Every GitHub Action in CI, including GitHub's own (checkout, cache, upload-artifact), is pinned to a commit SHA, so a push or a moved tag in those repositories can't change what runs here.
- CI and the inclusive language check use the Node version pinned in `.mise.toml`, not whatever the runner ships.
- The inclusive language check runs the alex version pinned in `package-lock.json` without install scripts, instead of downloading the latest at run time, and only has read access to repository contents.
- Re-sampling a source with a huge row count no longer fails with a server error.
- Re-sampling a source with an unrecognised row limit returns the default 50-row sample instead of the whole file.
- Source samples split on CR-only and CRLF line endings too, and are capped at 1 MB, so a file with no LF line breaks or very long lines is no longer sent back whole.
- `docker compose up` publishes the prototyper on localhost only, not on every network interface.
- A mapping with a `priority`, `order` or `zip_order` outside 0 to 1000 is refused with a mapping error, instead of letting one small request use gigabytes of memory.
- `import:run` no longer writes error messages, which can hold source values, to stderr or to the Dagster run log. It writes only the error class and where it was raised.
- Previews refuse a source over 1 MB and stop after 5 seconds (and any one regex match after 1 second), and dropped files are refused over 200 MB, unpacked or not, or with archives nested more than 3 deep.
- A source file that can't be read gets a fixed error message instead of the server's own error text (which could include server file paths), and posting something that isn't a file gets a clean 400 instead of a server error.
- `docker compose up` publishes the prototyper on localhost only, not on every network interface.

### Added

- `bin/import` reads XML sources. A mapping with an `xml_record_xpath` builds an `NdrImport::Xml::Table` (with `format: xml_table`, which ndr_import needs before it reads an XML file), so each matching element becomes a record. The prototyper handles XML too: an XML mapping type with a record element and, per column, a path and attribute; a dropped XML file is sampled by record and drafted into an XML mapping, a basic XML example ships, and the Captured pane highlights where each output value came from in the XML.
- Browser prototyper for building [ndr_import](https://github.com/NHSDigital/ndr_import) mappings against real source data, with a live preview.
- Form and YAML mapping editors, kept in sync, for tabular, fixed-width and non-tabular mappings. The form writes value lookups as `replace` rules: exact matches (anchored, as NDRS mappings do) or regular expressions.
- Drag-and-drop source files (including zip and 7z), with sampling of large files and a drafted first mapping.
- `bin/import` command-line import for orchestration tools. It reads every table in a mapping file and every sheet and archived file in the source in one pass, and writes CSV, JSONL or Parquet files named as ndr_parquet does, with columns from the mapping, a JSON manifest and Dagster Pipes reporting.
- Docker image, whose default command serves the prototyper (no database needed), SBOM and weekly vulnerability scan.
- Multi-klass mappings (column-level `klass`, including `#n` instances), with a record type field in the form.
- Opt-in column lineage as SQL for [sqlglot](https://sqlglot.com/sqlglot/lineage.html) (`BELT_LINEAGE=sqlglot`): `bin/import` writes `<source>.lineage.json` next to its output, with tables named `belt.<mapping>.<klass>`, not by path.
- OpenLineage events from `bin/import` (set `BELT_LINEAGE=openlineage` and `OPENLINEAGE_URL`), with column-level lineage recording whether each field is transformed, and one `content` pseudo field for non-tabular sources.
- CI boots the Docker image with its default command and waits for its `/up` health check to pass.
- XML mappings can land a repeating element as one list with `array: true`, on its record's row or, given a `klass_section`, on each section's row; the raw value is a list too. The `xml_cell` settings that keep repeats on one row are implied. `bin/import` refuses such fields for CSV, and writes them as `list<string>` columns in Parquet (#143). The prototyper has a "Collect repeats into a list" option, shows lists item by item, drafts repeated elements as lists, and ships a COSD-shaped example.
- The mapping form can set row_identifier, an XML shared_klass, metadata_klass and klass_section, and the :filename and :xmlns columns.
- An XML table's `shared_klass` (e.g. the record's id) is written once per record and copied into every other klass's rows, repeated sections included (#146). A record writes no row for a klass it has no element for, and `row_identifier` works for XML (`uuid` is a UUIDv7).
- An XML table's `metadata_klass` reads a file's header like a record, written as one row per file.
- An XML table's `:filename` column gives the source file's name instead of aborting the import (#158).
- An XML table's `:xmlns` virtual column gives the file's root element's namespace URI.
- XML mappings can land a repeating element with more than one part (attributes, text or child elements) as one list of records, with `array: { part: <name> }` on each part (#147).
- The mapping form can set row_identifier, an XML shared_klass, metadata_klass and klass_section, and the :filename and :xmlns columns.
- A repeated XML element's text is read beside its attributes, a repeat directly in the record can be mapped by its attribute, and an attribute only some repeats have is no longer listed twice.

### Changed

- Gems updated (including design_system 0.15.2, view_component 4.25 and google-protobuf 4.37), with design_system-hdi moved to the commit that supports design_system 0.15.2.

### Fixed

- Removing a column or field in the mapping form no longer moves or drops the YAML-only options (`map`, `rawtext_name`, ...) of the ones after it on later previews.
- Switching a fixed-width mapping to another type in the form drops its columns' `unpack_pattern`, so it is no longer still read as fixed-width.
- The Tab delimiter works, in the prototyper and as `bin/import`'s `DELIMITER`, instead of being read as none given.
- An XML mapping with a `metadata_klass` is refused if its `xml_record_xpath` doesn't start with an element name (`//Record`, `Record[@type="full"]`), instead of reading its records as the file's metadata.
- An XML mapping whose `shared_klass` has more than one numbered instance (`Linkage#1`, `Linkage#2`) is refused, and a shared element repeated in a record lands its own values, instead of the first's each time.
- The Docker image runs as any uid (`docker run --user`), not only as `rails`.
- An XML element repeated directly in the record, mapped without `array:`, lands a row per repeat instead of aborting the import (#162).
- Changing the row-limit dropdown after the cached file is lost, or when the server returns an error, shows a message instead of wiping the source pane.
- Changing the row-limit dropdown while a dropped file is still uploading, or changing it twice quickly, no longer shows a sample of the wrong file.
- MegaLinter's stylelint check reads `.scss` stylesheets as SCSS instead of failing to parse them as plain CSS.
- MegaLinter's eslint and stylelint checks install the project's dev dependencies, so they no longer fail with a missing `node_modules/.bin` executable.
- The SBOM's `*.digest.txt` records `image@sha256:…` instead of repeating the image name (`image@image@sha256:…`) when Docker reports a repo digest, as it does on the CI runner.
