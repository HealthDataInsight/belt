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
bin/setup   # installs gems, prepares the database, then starts bin/dev
```

Or with Docker, no local Ruby needed:

```sh
docker compose up --build
```

Either way, open <http://localhost:3000> (set `PORT` to use a different port). Choose one of the
bundled examples to see a working source/mapping pair, or drop in your own source file; if the
mapping is empty, belt drafts a first one from the file's columns. To add an example, put a
`NAME.txt` source and a matching `NAME.yml` mapping in [`examples/`](examples).

The prototyper has no authentication and is meant to run on your own machine. Don't deploy it
where others can reach it, especially if you're loading real patient data.

## Running an import from the CLI

The same mapping engine the browser preview uses is also available as a plain CLI command, for
running a real import as a step in an orchestration tool (Dagster, etc.):

```sh
docker build -t app .

docker run --rm -v /path/to/data:/data -e SECRET_KEY_BASE_DUMMY=1 \
  app bin/import /data/mapping.yml /data/source.csv /data/out.csv
```

`bin/import MAPPING SOURCE OUTPUT [DELIMITER]` reads `SOURCE` (unpacking it first if it's a
`.zip`/`.7z` archive), runs it through `MAPPING`, and streams the result to `OUTPUT` as CSV or
JSONL, picked from `OUTPUT`'s extension (`.jsonl`, anything else defaults to CSV with a warning if
unrecognised). `SOURCE`'s format is auto-detected from its extension via `NdrImport::File::Registry`
-- CSV, delimited, fixed-width/non-tabular text, Excel, Word, PDF and more, whatever ndr_import
itself supports -- rather than assuming plain CSV/text.

A mapping with more than one distinct column-level `klass` (and no table-level one) yields one
record per klass per source row, so it writes one file per klass next to `OUTPUT` instead, e.g. `out.csv` becomes
`out.PathologyKlass_1.csv` and `out.RtdsKlass.csv` (anything other than letters, digits, `.`, `-`
and `_`, such as the `#` in `PathologyKlass#1`, becomes `_`). Under Dagster Pipes, `row_count` is
the total and `row_count.<klass>` is the count for each klass.

The image runs in `RAILS_ENV=production` by default, which requires a secret key even for this
command -- pass either `SECRET_KEY_BASE_DUMMY=1` (as above) or a real `RAILS_MASTER_KEY`.

### OpenLineage

Set `OPENLINEAGE_URL` (e.g. `http://marquez:5000`) and `bin/import` also posts
[OpenLineage](https://openlineage.io) `START`/`COMPLETE`/`FAIL` events to its `/api/v1/lineage`
endpoint, with column-level lineage worked out from the mapping. For each output field, the events
record which source column(s) feed it, and whether it passes through unchanged (`IDENTITY`) or is
changed by the mapping (`TRANSFORMATION`, e.g. `clean: :nhsnumber`). Non-tabular sources have no real
columns, so every field comes from one `content` pseudo field, and its transformation description
starts with the lines and pattern it's captured with. Datasets are named as the OpenLineage
[naming spec](https://openlineage.io/docs/spec/naming) says for local files: namespace `file`, name the
path. `OPENLINEAGE_NAMESPACE` sets the job namespace (default `belt`), and `OPENLINEAGE_API_KEY` is sent as a bearer token. If the lineage backend can't be
reached, the import only warns; it doesn't fail.

To try it locally, clone [Marquez](https://github.com/ilum-cloud/marquez) and run
`./docker/up.sh --api-port 9000 --api-admin-port 9001 --web-port 3001 --detach` (ports moved off
macOS's reserved 5000, and off belt's 3000), then import with `OPENLINEAGE_URL=http://localhost:9000`
and browse the lineage at `http://localhost:3001`. Marquez's UI shows one namespace at a time, so
switch it to `file` to list the datasets. It also only reads the deprecated field-level
`transformationType`, which belt doesn't send, so it won't show `IDENTITY`/`TRANSFORMATION`.

## Software Bill of Materials (SBOM)

`bin/sbom` generates a CycloneDX SBOM for the production image this repo
builds (resolved from `docker-compose.yml` via `docker compose config`), and
`bin/sbom-scan` adds a HIGH/CRITICAL CVE triage report. Both use
[Trivy](https://trivy.dev) run as a container, so no local install is needed.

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
