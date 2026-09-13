# README

This README would normally document whatever steps are necessary to get the
application up and running.

Things you may want to cover:

* Ruby version

* System dependencies

* Configuration

* Database creation

* Database initialization

* How to run the test suite

* Services (job queues, cache servers, search engines, etc.)

* Deployment instructions

* ...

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
