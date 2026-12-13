#!/bin/bash
# Run against a disposable iOS simulator with both bundles installed and the demo gateway running.
set -euo pipefail
: "${SIM:?Set a simulator UDID}" "${ERGON_PROVIDER_TOKEN:?}" "${ERGON_CLIENT_TOKEN:?}"
out="$(mktemp -d "${TMPDIR:-/tmp}/ErgonFlow.XXXXXXXX")"
mkdir "$out/Tests" "$out/Host"
cp "$(dirname "$0")/Flow.swift" "$out/Tests/"
cd "$out"
cat > Host/App.swift <<'SWIFT'
import SwiftUI
@main struct Harness: App {
    var body: some Scene { WindowGroup { Text("Ergon UI tests") } }
}
SWIFT
cat > project.yml <<'YML'
name: Harness
options:
  bundleIdPrefix: org.ergon.local
  deploymentTarget: {iOS: "26.1"}
settings: {GENERATE_INFOPLIST_FILE: true, SWIFT_VERSION: "6.0"}
targets:
  Host: {type: application, platform: iOS, sources: [Host]}
  Tests:
    type: bundle.ui-testing
    platform: iOS
    sources: [Tests]
    settings: {TEST_TARGET_NAME: Host}
    dependencies: [{target: Host}]
schemes:
  Harness:
    build: {targets: {Host: all, Tests: [test]}}
    test: {targets: [Tests]}
YML
export SIMCTL_CHILD_ERGON_PORT="${ERGON_PORT:-4783}"
SIMCTL_CHILD_ERGON_PROVIDER_TOKEN="$ERGON_PROVIDER_TOKEN" \
  xcrun simctl launch --terminate-running-process "$SIM" org.ergon.demo.Books
SIMCTL_CHILD_ERGON_CLIENT_TOKEN="$ERGON_CLIENT_TOKEN" \
  xcrun simctl launch --terminate-running-process "$SIM" org.ergon.demo.Assistant
unset ERGON_PROVIDER_TOKEN ERGON_CLIENT_TOKEN ERGON_READER_TOKEN
xcodegen generate
xcodebuild -quiet -scheme Harness -destination "platform=iOS Simulator,id=$SIM" \
  -derivedDataPath "$out/build" -parallel-testing-enabled NO -resultBundlePath "$out/Flow.xcresult" test
echo "UI results in $out/Flow.xcresult"
