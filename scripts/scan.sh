#!/usr/bin/env bash
# Scans for known vulnerabilities, unsafe settings and leaked secrets. Fails on HIGH or CRITICAL findings.
set -euo pipefail
cd "$(dirname "$0")/.."
# Version 0.76.2, pinned by digest: some Trivy releases were tampered with in March 2026, and tags can be moved.
trivy=ghcr.io/aquasecurity/trivy@sha256:8f6bb947dbc528902e11f2f5be52f7b519f6a39d5d148f41166f2040499768fb
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
# The scanner sees read-only files. It gets no access to Docker itself.
scan() {
  docker run --rm -v trivy-cache:/root/.cache -v "$PWD:/repo:ro" -v "$tmp:/images:ro" -w /repo "$trivy" \
    "$@" --quiet --severity HIGH,CRITICAL
}

echo "== Libraries, settings and secrets"
# Git ignores the Terraform state, which holds the local cluster's keys.
scan fs --scanners vuln,misconfig,secret --helm-values chart/values-local.yaml \
  --skip-dirs '**/.terraform' --skip-files '**/*.tfstate*' --exit-code 1 .

echo "== App image"
docker build -q -t flash-sale:scan app
docker save flash-sale:scan -o "$tmp/app.tar"
scan image --scanners vuln --ignore-unfixed --exit-code 1 --input /images/app.tar

# The database images come from their official publishers, who fix them. Reported, but does not fail.
for image in redis:7-alpine postgres:17-alpine; do
  echo "== $image (report only)"
  docker pull -q "$image" >/dev/null
  docker save "$image" -o "$tmp/db.tar"
  scan image --scanners vuln --ignore-unfixed --input /images/db.tar --format json |
    grep -oE '"Severity": "[A-Z]+"' | sort | uniq -c || echo "nothing found"
done
echo "PASS: scan"
