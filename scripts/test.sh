#!/bin/bash
# test.sh — run every test suite in the repo.
#
# Five suites, in order:
#   1. `swift test --package-path MactrixLibrary` — the local SPM package's
#      unit tests.
#   2. `swift test --package-path spike/TimelineSpike` — the timeline spike
#      package's unit tests.
#   3. `xcodebuild test -scheme MactrixTests` — the app test plan, which
#      runs the MactrixLibrary tests through the app project's test plan.
#   4. `xcodebuild test -scheme MactrixIntegrationTests` — the S-05 headless
#      login/discovery integration test against davlin.io. Skips itself
#      (exit 0) unless MATRIX_DEV_USER / MATRIX_DEV_PASSWORD are present in
#      its environment; see MactrixIntegrationTests/LoginIntegrationTests.swift
#      for how to supply them, both from Xcode and headlessly. The scheme
#      builds its app host in the Test configuration, bundle ID
#      io.davlin.matrixclient.tests (MATRIX-213): the host has its own sandbox
#      container and keychain items, never the daily app's, and it restores
#      no saved session unless the test injected the dev account.
#      TestHostIdentityTests fails if the host gets the daily identity again.
#   5. `xcodebuild test -scheme MactrixiOS` — the iOS app's unit tests
#      (MactrixiOSTests) on an iOS Simulator, code signing off. The device
#      comes from scripts/ios-sim-destination.sh: the "iPhone 17" of the
#      snapshot references when available, else another iPhone, where the
#      snapshot tests skip. Set IOS_SIM_DESTINATION to override.
#
# Exits non-zero if any suite fails.
#
# Usage: scripts/test.sh (runs correctly from any working directory)

set -euo pipefail

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
repo_root="$(git -C "$script_dir" rev-parse --show-toplevel 2>/dev/null || dirname "$script_dir")"

if [[ -n "${DEVELOPER_DIR:-}" ]]; then
    : # respect the caller's DEVELOPER_DIR
elif [[ -d "/Applications/Xcode.app" ]]; then
    export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
elif [[ -d "/Applications/Xcode-beta.app" ]]; then
    export DEVELOPER_DIR="/Applications/Xcode-beta.app/Contents/Developer"
else
    echo "error: no usable Xcode found. Set DEVELOPER_DIR, or install" >&2
    echo "Xcode.app or Xcode-beta.app in /Applications." >&2
    exit 1
fi

echo "Using DEVELOPER_DIR=${DEVELOPER_DIR}"

cd "$repo_root"

# MATRIX-128: the build data lives in the checkout (build/ is gitignored), so
# `git worktree remove` deletes it with the worktree. Xcode's default, one
# ~5 GB folder per checkout path under ~/Library/Developer/Xcode/DerivedData,
# outlived every removed agent worktree. Set DERIVED_DATA_PATH to override.
derived_data="${DERIVED_DATA_PATH:-$repo_root/build/DerivedData}"

echo "==> swift test --package-path MactrixLibrary"
swift test --package-path MactrixLibrary

echo "==> swift test --package-path spike/TimelineSpike"
swift test --package-path spike/TimelineSpike

echo "==> xcodebuild test -scheme MactrixTests"
xcodebuild test \
    -project Mactrix.xcodeproj \
    -scheme MactrixTests \
    -destination "platform=macOS,arch=arm64" \
    -disableAutomaticPackageResolution \
    -derivedDataPath "$derived_data"

echo "==> xcodebuild test -scheme MactrixIntegrationTests"
xcodebuild test \
    -project Mactrix.xcodeproj \
    -scheme MactrixIntegrationTests \
    -destination "platform=macOS,arch=arm64" \
    -disableAutomaticPackageResolution \
    -derivedDataPath "$derived_data"

ios_destination="$("$script_dir/ios-sim-destination.sh")"

echo "==> xcodebuild test -scheme MactrixiOS (${ios_destination})"
xcodebuild test \
    -project Mactrix.xcodeproj \
    -scheme MactrixiOS \
    -destination "$ios_destination" \
    -disableAutomaticPackageResolution \
    -derivedDataPath "$derived_data" \
    CODE_SIGNING_ALLOWED=NO
