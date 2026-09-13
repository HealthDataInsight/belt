# ETL/ELT Mapper and Prototyper

A tool for building [ndr_import](https://github.com/NHSDigital/ndr_import) mapping files against
real source data: preview them interactively in the browser, or run a real transformation from the
CLI as a step in an orchestration tool.

## Running a transform from the CLI

The same mapping engine the browser preview uses is also available as a plain CLI command, for
running a real transformation as a step in an orchestration tool (Dagster, etc.):

```
docker build -t app --secret id=github_token,src=<(gh auth token) .

docker run --rm -v /path/to/data:/data -e SECRET_KEY_BASE_DUMMY=1 \
  app bin/transform /data/mapping.yml /data/source.csv /data/out.csv
```

`bin/transform MAPPING SOURCE OUTPUT [DELIMITER]` reads `SOURCE` (unpacking it first if it's a
`.zip`/`.7z` archive), runs it through `MAPPING`, and writes the result as CSV to `OUTPUT`.

The image runs in `RAILS_ENV=production` by default, which requires a secret key even for this
command -- pass either `SECRET_KEY_BASE_DUMMY=1` (as above) or a real `RAILS_MASTER_KEY`.

## SBOM

`make sbom` generates a CycloneDX SBOM for the production image this repo
builds (resolved from `docker-compose.yml` via `docker compose config`), and
`make sbom-scan` adds a HIGH/CRITICAL CVE triage report. Both use
[Trivy](https://trivy.dev) run as a container, so no host install is needed.

```sh
make sbom       # CycloneDX SBOM → sbom/ (gitignored)
make sbom-scan  # HIGH/CRITICAL CVE report → sbom/ (report-only, never fails)
```

Output lands in the gitignored `sbom/` directory, plus an `*.digest.txt`
recording the exact `sha256:` image digest scanned — the tag is mutable, so
the digest is what pins reproducibility.
`.github/workflows/sbom.yml` regenerates these weekly (and on manual
re-run) and uploads them as artifacts (90-day retention). See
[SECURITY.md](SECURITY.md) for how this fits with `bin/bundler-audit` and
`bin/brakeman`.
