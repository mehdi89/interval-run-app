#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

echo "=== 1. RunCore Swift Package Tests ==="
swift test --package-path RunCore

echo "=== 2. Build iOS & watchOS Simulator Targets (Debug & Release) ==="
for config in Debug Release; do
    for platform in iOS watchOS; do
        scheme=IntervalRun
        if [[ $platform == watchOS ]]; then scheme=RunWatch; fi
        echo "--- Building $scheme ($platform Simulator, $config) ---"
        xcodebuild -project IntervalRun.xcodeproj \
            -scheme "$scheme" \
            -configuration "$config" \
            -destination "generic/platform=$platform Simulator" \
            -derivedDataPath build/derived \
            CODE_SIGN_IDENTITY="-" \
            CODE_SIGNING_REQUIRED=NO \
            build
    done
done

if [[ "${SKIP_SIM_TESTS:-0}" == "1" ]]; then
    echo "Skipping simulator test suites (SKIP_SIM_TESTS=1)."
    exit 0
fi

PHONE_ID="${TEST_PHONE_ID:-}"
if [[ -z "$PHONE_ID" ]]; then
    PHONE_ID=$(xcrun simctl list devices available -j | python3 -c '
import json, re, sys
data = json.load(sys.stdin)["devices"]
candidates = []
for runtime, devices in data.items():
    m = re.search(r"iOS-(\d+)-(\d+)", runtime)
    if not m:
        continue
    ver = (int(m.group(1)), int(m.group(2)))
    if ver[0] < 26:
        continue
    for d in devices:
        if d.get("isAvailable", True) and "iPhone" in d.get("name", ""):
            candidates.append((ver, d.get("state") == "Booted", d["name"], d["udid"]))
if not candidates:
    sys.exit(0)
candidates.sort(reverse=True)
print(candidates[0][3])
')
fi

if [[ -n "$PHONE_ID" ]]; then
    echo "=== 3. Running Unit, Integration & UI Tests on Simulator $PHONE_ID ==="
    rm -rf build/TestResults.xcresult
    xcodebuild -project IntervalRun.xcodeproj \
        -scheme IntervalRun \
        -destination "platform=iOS Simulator,id=$PHONE_ID" \
        -derivedDataPath build/derived \
        -resultBundlePath build/TestResults.xcresult \
        CODE_SIGN_IDENTITY="-" \
        CODE_SIGNING_REQUIRED=NO \
        test
else
    echo "WARNING: No compatible iOS >= 26 iPhone simulator found. Set TEST_PHONE_ID to run simulator tests."
fi
