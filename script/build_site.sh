#!/usr/bin/env bash
# Assemble the GitHub Pages site for miulu.eonsen.app.
#   /                 → site/ (project homepage)
#   /v1/...           → 404.html, the static share landing page from web/share
#   /.well-known/...  → Apple App Site Association for universal links
# Usage: ./script/build_site.sh [output-dir]   (default: .build/site)
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="${1:-$ROOT_DIR/.build/site}"
SHARE="$ROOT_DIR/web/share"

rm -rf "$OUT"
mkdir -p "$OUT/.well-known"
cp -R "$ROOT_DIR/site/." "$OUT/"
rm -f "$OUT"/assets/screenshots/raw-*.png
cp "$SHARE/index.html" "$OUT/404.html"
cp "$SHARE/link.mjs" "$SHARE/logo.svg" "$OUT/"
cp "$SHARE/.well-known/apple-app-site-association" "$OUT/.well-known/"
# Publish dot-directories such as .well-known as-is.
touch "$OUT/.nojekyll"

echo "Site assembled in $OUT"
