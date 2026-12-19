#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PACKAGE_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
OUTPUT_DIR="${FILTER_ASSETS_OUTPUT_DIR:-$PACKAGE_ROOT/reproduced}"
CHECKSUM_FILE="${FILTER_ASSETS_CHECKSUM_FILE:-$PACKAGE_ROOT/checksums.sha256}"
# Relative overrides mean the caller's directory, as in reproduce.sh; resolve
# them before the cd below.
case "$OUTPUT_DIR" in /*) ;; *) OUTPUT_DIR="$PWD/$OUTPUT_DIR" ;; esac
case "$CHECKSUM_FILE" in /*) ;; *) CHECKSUM_FILE="$PWD/$CHECKSUM_FILE" ;; esac
cd "$OUTPUT_DIR"
shasum -a 256 -c "$CHECKSUM_FILE"
swift run --build-system native --disable-sandbox --package-path "$PACKAGE_ROOT/Tools/Reproducer" filter-assets-reproducer validate-user-script-artifacts \
  --resources-dir "$OUTPUT_DIR/Sources/FilterAssets/Resources/AdBlock" \
  --checksums-file "$CHECKSUM_FILE" \
  --metadata-dir "$OUTPUT_DIR"
