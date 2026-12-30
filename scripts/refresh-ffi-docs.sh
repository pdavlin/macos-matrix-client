#!/bin/bash
# Refresh docs/ffi/ from the SDK package in Vendor/. See docs/ffi/README.md for
# what these files are and why they are vendored.
#
# Usage: scripts/refresh-ffi-docs.sh
# Works from any current working directory.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." >/dev/null 2>&1 && pwd)"
FFI_DOCS_DIR="$REPO_ROOT/docs/ffi"
PACKAGE_DIR="$REPO_ROOT/Vendor/matrix-rust-components-swift"
SOURCE_DIR="$PACKAGE_DIR/Sources/MatrixRustSDK"

if [ ! -d "$SOURCE_DIR" ]; then
  echo "error: $SOURCE_DIR does not exist" >&2
  exit 1
fi

echo "Refreshing $FFI_DOCS_DIR from $SOURCE_DIR"

find "$FFI_DOCS_DIR" -maxdepth 1 -name '*.swift' -type f -delete
cp "$SOURCE_DIR"/*.swift "$FFI_DOCS_DIR/"

echo "Copied $(find "$FFI_DOCS_DIR" -maxdepth 1 -name '*.swift' -type f | wc -l | tr -d ' ') .swift files."
grep -E '^let (tag|checksum) ' "$PACKAGE_DIR/Package.swift"
