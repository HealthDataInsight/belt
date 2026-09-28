<!-- markdownlint-disable-file MD024 -->
# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- Browser prototyper for building [ndr_import](https://github.com/NHSDigital/ndr_import) mappings against real source data, with a live preview.
- Form and YAML mapping editors, kept in sync, for tabular, fixed-width and non-tabular mappings.
- Drag-and-drop source files (including zip and 7z), with sampling of large files and a drafted first mapping.
- `bin/import` command-line import for orchestration tools, with CSV or JSONL output and Dagster Pipes reporting.
- Docker image, SBOM and weekly vulnerability scan.
