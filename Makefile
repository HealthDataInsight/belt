.PHONY: sbom sbom-scan

# CycloneDX SBOM + CVE triage for the app's production image (docker compose
# config --images). See bin/sbom, bin/sbom-scan, and SECURITY.md for what/why.
sbom:
	@bin/sbom

sbom-scan:
	@bin/sbom-scan
