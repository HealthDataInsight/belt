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

## Running an import from the CLI

The same mapping engine the browser preview uses is also available as a plain CLI command, for
running a real import as a step in an orchestration tool (Dagster, etc.):

```sh
docker build -t app --secret id=github_token,src=<(gh auth token) .

docker run --rm -v /path/to/data:/data -e SECRET_KEY_BASE_DUMMY=1 \
  app bin/import /data/mapping.yml /data/source.csv /data/out.csv
```

`bin/import MAPPING SOURCE OUTPUT [DELIMITER]` reads `SOURCE` (unpacking it first if it's a
`.zip`/`.7z` archive), runs it through `MAPPING`, and streams the result to `OUTPUT` as CSV or
JSONL, picked from `OUTPUT`'s extension (`.jsonl`, anything else defaults to CSV with a warning if
unrecognised). `SOURCE`'s format is auto-detected from its extension via `NdrImport::File::Registry`
-- CSV, delimited, fixed-width/non-tabular text, Excel, Word, PDF and more, whatever ndr_import
itself supports -- rather than assuming plain CSV/text.

The image runs in `RAILS_ENV=production` by default, which requires a secret key even for this
command -- pass either `SECRET_KEY_BASE_DUMMY=1` (as above) or a real `RAILS_MASTER_KEY`.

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
