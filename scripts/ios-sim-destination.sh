#!/bin/bash
# ios-sim-destination.sh — print an xcodebuild -destination for an iPhone
# simulator.
#
# Order:
#   1. IOS_SIM_DESTINATION from the environment, as-is
#   2. "iPhone 17" on the iOS version of the snapshot references
#      (`SnapshotRuntime`, MATRIX-307), if this machine has it
#   3. "iPhone 17", if `xcrun simctl list devices available` has one; the
#      snapshot tests skip there
#   4. the first available iPhone simulator, by UDID
# Fails with a clear message if no iPhone simulator is available.
#
# Used by the CI workflow, and by scripts/test.sh when IOS_SIM_DESTINATION or
# CI is set. A local scripts/test.sh run makes its own simulator (MATRIX-322).
#
# Usage: destination="$(scripts/ios-sim-destination.sh)"

set -euo pipefail

if [[ -n "${IOS_SIM_DESTINATION:-}" ]]; then
    echo "$IOS_SIM_DESTINATION"
    exit 0
fi

devices="$(xcrun simctl list devices available)"

if "$(dirname -- "${BASH_SOURCE[0]}")/ios-snapshots.sh" destination 2>/dev/null; then
    exit 0
fi
echo "warning: no simulator of the iOS snapshot references, so those tests skip" >&2

if grep -Eq '^ +iPhone 17 \(' <<<"$devices"; then
    echo "platform=iOS Simulator,name=iPhone 17"
    exit 0
fi

udid="$(grep -E '^ +iPhone ' <<<"$devices" | head -n 1 \
    | grep -Eo '[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}' || true)"

if [[ -z "$udid" ]]; then
    echo "error: no available iPhone simulator. Install an iOS Simulator" >&2
    echo "runtime with: xcodebuild -downloadPlatform iOS" >&2
    exit 1
fi

echo "platform=iOS Simulator,id=${udid}"
