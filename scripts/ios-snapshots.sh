#!/bin/bash
# ios-snapshots.sh — run, record, and check the iOS snapshot tests
# (MactrixiOSTests/*SnapshotTests.swift, MATRIX-307).
#
#   test           Compare with the references in MactrixiOSTests/__Snapshots__.
#   record         Delete the references, make new ones, and compare with them.
#                  Look at each changed picture before a commit.
#   accept FOLDER  Make the ".actual.png" pictures in FOLDER the references.
#                  FOLDER is ios-snapshot-failures, or the CI artifact
#                  "ios-snapshot-failures" after its download.
#   simulator      Make a new simulator of the references and print its UDID.
#                  The caller deletes it (scripts/test.sh). Exits 3 if this
#                  machine does not have the iOS runtime of the references.
#   runtime        Fail if the simulator of the references is not installed.
#   destination    Print that simulator as an xcodebuild -destination.
#   filter VERB    Print "-VERB-testing" for each snapshot class, for
#                  xcodebuild. VERB is "only" or "skip".
#   check LOG      Show how much each picture in the test LOG differs. Fail if
#                  a snapshot test failed or skipped, or if the log does not
#                  have one test for each reference.
#
# CI uses the last four, so a missing runtime is not a silent skip there.
# `destination` picks the first simulator of the references on the machine.
# The iOS version and the device are in MactrixiOSTests/SnapshotTestCase.swift.
#
# `test` and `record` make their own simulator and delete it at the end, also
# after a failure, Ctrl-C, or SIGTERM (MATRIX-322). So two runs at the same
# time, from two worktrees, do not use one simulator: a second install and
# launch of the app on one simulator stops the tests of the first. The
# simulator has the name of the device, because the tests compare that name
# (SIMULATOR_DEVICE_NAME), so the script uses only its UDID. They start the
# tests with `simctl launch`, because `xcodebuild test` often hung for iOS on
# Patrick's Mac. After a fault, the logs are in ios-snapshot-failures with the
# pictures. DERIVED_DATA_PATH and DEVELOPER_DIR work as in build.sh.

set -euo pipefail

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
repo_root="$(dirname "$script_dir")"
source_file="$repo_root/MactrixiOSTests/SnapshotTestCase.swift"
references="$repo_root/MactrixiOSTests/__Snapshots__"
failures="$repo_root/ios-snapshot-failures"
bundle_id="io.davlin.matrixclient.ios"

if [[ -z "${DEVELOPER_DIR:-}" && -d "/Applications/Xcode.app" && -z "${CI:-}" ]]; then
    export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

version="$(sed -n 's/.*static let systemVersion = "\(.*\)"/\1/p' "$source_file")"
build="$(sed -n 's/.*static let build = "\(.*\)"/\1/p' "$source_file")"
device="$(sed -n 's/.*static let deviceName = "\(.*\)"/\1/p' "$source_file")"
# The identifier and not the version: the CI image has a second runtime with
# the version 27.2, for new devices only (iOS-27-2-iPhone19-4).
runtime_id="com.apple.CoreSimulator.SimRuntime.iOS-${version//./-}"

fail() {
    # The first form is an annotation on the CI run, where %0A is a new line.
    if [[ -n "${GITHUB_ACTIONS:-}" ]]; then
        local text="$*"
        echo "::error::${text//$'\n'/%0A}"
    fi
    echo "error: $*" >&2
    exit 1
}

count_references() {
    find "$references" -name '*.png' 2>/dev/null | wc -l | tr -d ' '
}

# The UDID of the simulator of the references, or nothing.
find_simulator() {
    xcrun simctl list devices available -j | jq -r --arg runtime "$runtime_id" --arg device "$device" \
        '[.devices[$runtime] // [] | .[] | select(.name == $device) | .udid] | first // empty'
}

# Prints "true" if this machine has the iOS runtime of the references, else
# "false". Fails if it cannot read the runtimes.
has_runtime() {
    local json
    json="$(xcrun simctl list runtimes -j)" || return 1
    jq -r --arg runtime "$runtime_id" \
        'any(.runtimes[]; .identifier == $runtime and .isAvailable)' <<<"$json"
}

# A new simulator of the references. Prints its UDID.
make_simulator() {
    xcrun simctl create "$device" "$device" "$runtime_id"
}

destination() {
    local udid
    udid="$(find_simulator)"
    [[ -n "$udid" ]] && echo "platform=iOS Simulator,id=$udid"
}

runtime() {
    echo "The iOS simulator runtimes of this machine:"
    xcrun simctl list runtimes | grep '^iOS' || true
    if [[ -z "$(find_simulator)" ]]; then
        fail "no $device with iOS $version, so the iOS snapshot tests cannot run." \
            "Get the runtime (xcodebuild -downloadPlatform iOS -buildVersion $version)," \
            "or record the references on a version that CI has (\"iOS snapshots\" in CLAUDE.md)."
    fi
    local found
    found="$(xcrun simctl list runtimes -j | jq -r --arg runtime "$runtime_id" \
        '.runtimes[] | select(.identifier == $runtime) | .buildversion')"
    echo "The snapshot tests use iOS $version ($found) on $device. The references are from $build."
}

# The snapshot classes, one on each line.
classes() {
    (cd "$repo_root/MactrixiOSTests" && ls -- *SnapshotTests.swift) | sed 's/\.swift$//'
}

filter() {
    [[ "$1" == only || "$1" == skip ]] || fail "filter needs \"only\" or \"skip\""
    classes | sed "s|^|-$1-testing:MactrixiOSTests/|"
}

# The number of snapshot tests in LOG ($1) with the result $2.
count_tests() {
    { grep -oE "Test Case '-\[MactrixiOSTests\.[A-Za-z]*SnapshotTests [A-Za-z0-9]*\]' ($2)" "$1" || true; } | sort -u | wc -l | tr -d ' '
}

# The lines of `PictureFiles.log` in LOG ($1). A terminal adds a \r.
pictures() {
    { grep -o '\[iOS snapshot\] .*' "$1" || true; } | tr -d '\r' | sed 's/^\[iOS snapshot\] //' | sort
}

check() {
    local log="$1" skipped ran expected failed
    skipped="$(count_tests "$log" skipped)"
    ran="$(count_tests "$log" "passed|failed")"
    expected="$(count_references)"
    failed="$(count_tests "$log" failed)"
    # One line for each picture, also for one that passed.
    pictures "$log"
    { grep -o '\[iOS snapshot run\] .*' "$log" || true; } | tr -d '\r' | sort -u
    echo "iOS snapshots: $ran compared, $skipped skipped, $expected references of iOS $version on $device."
    if [[ "$skipped" -ne 0 ]]; then
        fail "$skipped iOS snapshot tests skipped: $(grep -m 1 -o 'Test skipped - .*' "$log" | tr -d '\r' || true)"
    fi
    if [[ "$ran" -eq 0 || "$ran" -ne "$expected" ]]; then
        fail "$ran iOS snapshot tests ran, but there are $expected references. Each test has one."
    fi
    if [[ "$failed" -ne 0 ]]; then
        fail "$failed of $ran iOS snapshot tests failed. The pictures are in ios-snapshot-failures."$'\n'"$(
            pictures "$log" | sed -n 's/^failed //p'
        )"
    fi
}

accept() {
    local folder="$1" picture name
    [[ -d "$folder" ]] || fail "no folder $folder"
    while IFS= read -r -d '' picture; do
        name="$(basename "$(dirname "$picture")")/$(basename "$picture" .actual.png).png"
        mkdir -p "$(dirname "$references/$name")"
        cp "$picture" "$references/$name"
        echo "$name"
    done < <(find "$folder" -name '*.actual.png' -print0)
}

build() {
    local derived_data="${DERIVED_DATA_PATH:-$repo_root/build/DerivedData}"
    app="$derived_data/Build/Products/Debug-iphonesimulator/Round.app"
    build_log="$work/build.log"
    echo "==> xcodebuild build-for-testing -scheme MactrixiOS"
    if ! xcodebuild build-for-testing \
        -project "$repo_root/Mactrix.xcodeproj" \
        -scheme MactrixiOS \
        -destination "generic/platform=iOS Simulator" \
        -disableAutomaticPackageResolution \
        -derivedDataPath "$derived_data" \
        ARCHS=arm64 CODE_SIGNING_ALLOWED=NO >"$build_log" 2>&1; then
        grep -E "error:" "$build_log" | sort -u | head -20 >&2
        fail "the build failed"
    fi
}

# Runs the snapshot classes in the app, as Xcode does. The log is $work/test.log.
# The app stays open after the tests, so the last line of the log ends the run.
launch() {
    local platform container names pid log="$work/test.log"
    platform="$(xcode-select -p)/Platforms/iPhoneSimulator.platform/Developer"
    names="$(classes | sed 's/^/MactrixiOSTests./' | paste -sd, -)"
    xcrun simctl install "$simulator" "$app"
    container="$(xcrun simctl get_app_container "$simulator" "$bundle_id" app)"
    SIMCTL_CHILD_DYLD_INSERT_LIBRARIES="$platform/usr/lib/libXCTestBundleInject.dylib" \
        SIMCTL_CHILD_XCTestBundlePath="$container/PlugIns/MactrixiOSTests.xctest" \
        SIMCTL_CHILD_DYLD_FRAMEWORK_PATH="$platform/Library/Frameworks:$platform/Library/PrivateFrameworks" \
        SIMCTL_CHILD_DYLD_LIBRARY_PATH="$platform/usr/lib" \
        xcrun simctl launch --console-pty "$simulator" "$bundle_id" -XCTest "$names" \
        -AppleLanguages "(en)" -AppleLocale en_US >"$log" 2>&1 &
    pid=$!
    for _ in $(seq 600); do
        sleep 1
        if grep -q "Test Suite 'Selected tests' [pf]" "$log" || ! kill -0 "$pid" 2>/dev/null; then break; fi
    done
    xcrun simctl terminate "$simulator" "$bundle_id" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
}

# At the end of `run`, also after a signal: stops the programs of this script,
# deletes its simulator, and keeps the logs of a run with a fault.
finish() {
    local status=$?
    pkill -P $$ 2>/dev/null || true
    if [[ -n "$simulator" ]]; then
        xcrun simctl delete "$simulator" && echo "==> deleted simulator $simulator" || true
    fi
    if [[ "$status" -ne 0 ]]; then
        mkdir -p "$failures"
        cp "$work"/*.log "$failures/" 2>/dev/null || true
        echo "The logs and the pictures: $failures" >&2
    fi
    rm -rf "$work"
    exit "$status"
}

run() {
    local mode="$1"
    runtime
    work="$(mktemp -d)"
    simulator=""
    rm -rf "$failures"
    trap finish EXIT
    # Bash goes on after Ctrl-C when the program in front, such as `simctl
    # bootstatus`, exits normally. This trap stops the run there.
    trap 'exit 130' INT
    build
    # From here, a TERM waits for the program in front. So a TERM in the
    # middle of the create waits for its UDID, and `finish` deletes the
    # simulator and keeps the logs (status 143).
    trap 'exit 143' TERM
    simulator="$(make_simulator)"
    echo "==> simulator $simulator ($device, iOS $version), only for this run"
    # In the background, so a TERM or Ctrl-C does not wait for the boot.
    xcrun simctl bootstatus "$simulator" -b >/dev/null &
    wait $!
    if [[ "$mode" == record ]]; then
        rm -rf "$references"
        echo "==> record"
        launch
        echo "$(count_references) references"
        rm -rf "$failures"
    fi
    echo "==> compare"
    launch
    check "$work/test.log"
}

case "${1:-}" in
    test | record) run "$1" ;;
    runtime) runtime ;;
    destination) destination ;;
    simulator)
        # Exit 3 only when the runtime is surely missing: then scripts/test.sh
        # uses a shared simulator. Each other fault is exit 1.
        if [[ -z "$version" || -z "$device" ]]; then
            echo "error: no systemVersion or deviceName in $source_file" >&2
            exit 1
        fi
        found="$(has_runtime)" || found=""
        case "$found" in
            true) make_simulator || exit 1 ;;
            false)
                echo "error: no iOS $version runtime ($runtime_id) on this machine" >&2
                exit 3
                ;;
            *)
                echo "error: could not read the iOS runtimes of this machine" >&2
                exit 1
                ;;
        esac
        ;;
    filter) filter "${2:-}" ;;
    check) check "${2:?the log of xcodebuild}" ;;
    accept) accept "${2:?a folder with .actual.png pictures}" ;;
    *)
        awk 'NR > 1 && !/^#/ { exit } NR > 1 { sub(/^# ?/, ""); print }' "${BASH_SOURCE[0]}"
        exit 2
        ;;
esac
