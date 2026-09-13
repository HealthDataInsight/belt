# Security

## Software Bill of Materials (SBOM)

We build our own production image (see `Dockerfile`), so the SBOM target is
that image: the Ruby base plus its apt layer (`curl`, `libjemalloc2`,
`sqlite3`, ...). It complements two checks already wired into `bin/ci`:
`bin/bundler-audit` (Ruby gems) and `bin/brakeman` (app code) — neither looks
at the OS packages the image ships with.

- `make sbom` — CycloneDX SBOM for the exact image `docker compose` resolves,
  written to the gitignored `sbom/` directory with the scanned `sha256:`
  digest recorded alongside (the tag is mutable; the digest pins
  reproducibility).
- Regenerable on demand, so it isn't committed — it's surfaced as a CI
  artifact by `.github/workflows/sbom.yml` (weekly + on demand, 90-day
  retention).

## Vulnerability management

- `make sbom-scan` — report-only CVE triage (Trivy). It never fails the
  build (`--exit-code 0`): findings haven't been triaged yet, so start as
  visibility, not a gate.
- Unlike a vendor base image, this one is ours to patch: a HIGH/CRITICAL
  finding is generally fixed by bumping `RUBY_VERSION` in the `Dockerfile`
  or the affected apt package, then rebuilding.
- **Cyber Essentials patching rule.** CE requires vulnerabilities rated
  **CVSS v3 ≥ 7.0 (or vendor high/critical)** with a fix available to be
  remediated within **14 days of the fix's release**.

No VEX suppression is applied yet (`--vex` isn't wired into `make
sbom-scan`) — add it if a scan turns up a class of findings that's reliably
not applicable here, the same way the noise gets triaged in other HDI repos.

### How this maps to the regimes

| Requirement                                 | Evidence here                                 |
|----------------------------------------------|-----------------------------------------------|
| DSPT — maintained software/asset inventory  | `make sbom` CycloneDX output                  |
| DSPT — vulnerability-management process     | `make sbom-scan` + weekly CI + this document  |
| CE — 14-day patching of CVSS ≥ 7 with a fix | bump `RUBY_VERSION` / apt package and rebuild |

## Reporting a vulnerability

Do not open a public issue for a security problem. Contact the maintainers
privately (the repository owners on GitHub) so it can be triaged before any
disclosure.
