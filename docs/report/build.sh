#!/usr/bin/env bash
# Turns report.html into docs/report.pdf with Google Chrome (macOS).
set -euo pipefail
cd "$(dirname "$0")"
profile=$(mktemp -d); trap 'rm -rf "$profile"' EXIT # Never touches your own Chrome profile.
"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --headless=new --user-data-dir="$profile" \
  --no-first-run --no-pdf-header-footer --print-to-pdf="$PWD/../report.pdf" "file://$PWD/report.html" 2>/dev/null
echo "Wrote docs/report.pdf"
