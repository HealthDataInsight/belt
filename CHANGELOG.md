<!-- markdownlint-disable-file MD024 -->
# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Security

- Ruby 4.0.9 (Onigmo regexp fix; ships resolv 0.7.2), crass 1.0.8, net-ssh 7.3.8 and thruster 0.1.27.
- Rails 8.1.4.1, rack 3.2.8, nokogiri 1.19.7, loofah 2.25.3, rails-html-sanitizer 1.7.2, addressable 2.9.2 and sqlite3 2.10.2.
- Docker image upgrades Debian packages at build time.
- GitHub Actions CI runs `bin/ci` on every PR and daily, with cached gems, plus Dependabot version updates.

### Added

- Browser prototyper for building [ndr_import](https://github.com/NHSDigital/ndr_import) mappings against real source data, with a live preview.
- Form and YAML mapping editors, kept in sync, for tabular, fixed-width and non-tabular mappings.
- Drag-and-drop source files (including zip and 7z), with sampling of large files and a drafted first mapping.
- `bin/import` command-line import for orchestration tools, with CSV or JSONL output and Dagster Pipes reporting.
- Docker image, SBOM and weekly vulnerability scan.
- Multi-klass mappings (column-level `klass`, including `#n` instances): one prototyper output tab and one `bin/import` output file per klass, and a per-column record type field in the form.
- OpenLineage events from `bin/import` (set `OPENLINEAGE_URL`), with column-level lineage recording whether each field is transformed, and one `content` pseudo field for non-tabular sources.
