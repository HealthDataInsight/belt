# Security

HDI takes security and the protection of private data extremely seriously. If you believe you have found a vulnerability or other issue which has compromised or could compromise the security of any of our systems and/or private data managed by our systems, please do not hesitate to contact us using the methods outlined below.

## Reporting a vulnerability

Please note, email is our preferred method of receiving reports.

### Email

If you wish to notify us of a vulnerability via email, please include detailed information on the nature of the vulnerability and any steps required to reproduce it.

You can reach us at [cybersecurity@healthdatainsight.org.uk](mailto:cybersecurity@healthdatainsight.org.uk).

## General Security Enquiries

If you have general enquiries regarding our cybersecurity, please reach out to us at the email address above.

## Software Bill of Materials (SBOM)

We build our own production image (see `Dockerfile`), so the SBOM target is
that image: the Ruby base plus its apt layer (`curl`, `libjemalloc2`,
...). It complements two checks already wired into `bin/ci`:
`bin/bundler-audit` (Ruby gems) and `bin/brakeman` (app code) — neither looks
at the OS packages the image ships with.

- `bin/sbom` — CycloneDX SBOM for the exact image `docker compose` resolves,
  written to the gitignored `sbom/` directory with the scanned `sha256:`
  digest recorded alongside (the tag is mutable; the digest pins
  reproducibility).
- The scanner itself is pinned by tag and digest in `Dockerfile.trivy`
  (Dependabot bumps it), not `aquasec/trivy:latest`: it runs with the
  Docker socket mounted, and Trivy's own tags were hijacked in March 2026
  ([GHSA-69fq-xp46-6x23](https://github.com/aquasecurity/trivy/security/advisories/GHSA-69fq-xp46-6x23)).
  The Trivy version is recorded in both the SBOM and the CVE report.
- Regenerable on demand, so it isn't committed — it's surfaced as a CI
  artifact by `.github/workflows/sbom.yml` (weekly + on demand, 90-day
  retention).

## Vulnerability management

- `bin/sbom-scan` — report-only CVE triage (Trivy). It never fails the
  build (`--exit-code 0`): findings haven't been triaged yet, so start as
  visibility, not a gate.
- Unlike a vendor base image, this one is ours to patch: a HIGH/CRITICAL
  finding is generally fixed by bumping the Ruby base image (tag and
  digest) in the `Dockerfile` or the affected apt package, then rebuilding.
- **Cyber Essentials patching rule.** CE requires vulnerabilities rated
  **CVSS v3 ≥ 7.0 (or vendor high/critical)** with a fix available to be
  remediated within **14 days of the fix's release**.

No VEX suppression is applied yet (`--vex` isn't wired into `bin/sbom-scan`)
— add it if a scan turns up a class of findings that's reliably not
applicable here, the same way the noise gets triaged in other HDI repos.

### How this maps to the regimes

| Requirement                                 | Evidence here                                 |
|---------------------------------------------|-----------------------------------------------|
| DSPT — maintained software/asset inventory  | `bin/sbom` CycloneDX output                   |
| DSPT — vulnerability-management process     | `bin/sbom-scan` + weekly CI + this document   |
| CE — 14-day patching of CVSS ≥ 7 with a fix | bump base image / apt package and rebuild     |
