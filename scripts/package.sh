#!/bin/bash
# Builds ApkMac.app and zips it for a GitHub release. Usage:
#   scripts/package.sh   # → dist/ApkMac.zip
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

scripts/build.sh
mkdir -p dist
rm -f dist/ApkMac.zip
ditto -c -k --sequesterRsrc --keepParent build/ApkMac.app dist/ApkMac.zip
echo "Packaged $ROOT/dist/ApkMac.zip"
shasum -a 256 dist/ApkMac.zip
