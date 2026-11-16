#!/bin/bash
# Writes dist/Assistant.zip with source only. Keys and personal data live outside this folder, so they aren't included.
set -euo pipefail
cd "$(dirname "$0")/.."

rm -f dist/Assistant.zip
mkdir -p dist
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
mkdir "$STAGE/Assistant"
cp -R Package.swift README.md CLAUDE.md Resources Sources scripts "$STAGE/Assistant/"
find "$STAGE" -name .DS_Store -delete
OUT="$PWD/dist/Assistant.zip"
(cd "$STAGE" && zip -qrX "$OUT" Assistant)
echo "Wrote $OUT"
