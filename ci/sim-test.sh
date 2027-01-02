#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 4rtofl
#
# SPDX-License-Identifier: MPL-2.0

# Runs the tests of Swift's side of `gashoHost` (app/Tests) on an iPhone simulator, after `xcodebuild
# build-for-testing`. They talk to ci/test-server.mjs on the Mac. Then looks that no token, cookie or setting of theirs
# is in the app's event log, in its run log or in the simulator's log of the app and of WebKit (ci/check-events.py --secrets).
#
#   sim-test.sh <derived data folder> <output folder>
#
# The output folder gets xcodebuild's output (tests.log), the results (tests.xcresult), the logs, and what the tests
# measured of WKWebView (page-facts.json: app/Tests/HostPageTests.swift).
set -uo pipefail
derived="$1"
mkdir -p "$2"
out="$(cd "$2" && pwd)"
here="$(cd "$(dirname "$0")" && pwd)"
bundle=org.Artofl.gasho.canary
# Until when the first crash report is waited for, in seconds after the start of this script: within the step's limit
# (ci.yml, 25 minutes; ci/workflows.test.mjs).
reports_until="${REPORTS_UNTIL:-1320}"

udid=$("$here/sim-device.sh") || exit 1
node "$here/test-server.mjs" 18730 > "$out/test-server.log" 2>&1 &
server_pid=$!
xcrun simctl spawn "$udid" log stream --style compact --level debug \
  --predicate 'process == "GashoCanary" OR process CONTAINS "WebContent" OR process CONTAINS "Networking"' \
  > "$out/tests-simulator.log" 2>&1 &
log_pid=$!
trap 'kill "$server_pid" "$log_pid" 2>/dev/null || true' EXIT

for _ in $(seq 30); do
  curl -fs http://127.0.0.1:18730/sockets > /dev/null && break
  sleep 1
done

# On Intel, macOS takes minutes to write the first report of a crash in the simulator, and seconds for the next ones.
# ci/sim-smoke.sh needs the report of the one it is sure to see (check-events.py, simulator_metal_bug): so the app is
# opened once first, for its GPU process to crash, and the first report is written while the tests run (and waited for
# below). Whether it crashes does not matter here. The app is then removed, with what it wrote.
if [ "$(uname -m)" = x86_64 ]; then
  echo "Opening the app once, for the first crash report"
  xcrun simctl install "$udid" "$derived/Build/Products/Release-iphonesimulator/GashoCanary.app"
  xcrun simctl launch "$udid" "$bundle"
  for _ in $(seq 180); do
    grep -q "gpuProcessDidExit: PID=[0-9]*, reason=Crash" "$out/tests-simulator.log" && break
    sleep 1
  done
  xcrun simctl terminate "$udid" "$bundle" 2>/dev/null || true
  xcrun simctl uninstall "$udid" "$bundle"
fi

# What it says meanwhile goes to tests.log.
echo "Running the tests"
status=0
xcodebuild test-without-building -xctestrun "$(ls "$derived"/Build/Products/*.xctestrun)" \
  -destination "id=$udid" -parallel-testing-enabled NO -resultBundlePath "$out/tests.xcresult" \
  -test-timeouts-enabled YES -maximum-test-execution-time-allowance 300 > "$out/tests.log" 2>&1 || status=1
# Each test and each failure; everything when no test ran.
grep -E "^Test Case .*(passed|failed|skipped)|error:|\*\* TEST" "$out/tests.log" || { tail -80 "$out/tests.log"; status=1; }

container="$(xcrun simctl get_app_container "$udid" "$bundle" data)"
cp "$container/Documents/events.jsonl" "$out/tests-events.jsonl" || status=1
cp "$container/Library/Caches/page-facts.json" "$out/page-facts.json" 2>/dev/null || true
kill "$log_pid" 2>/dev/null
python3 -I "$here/check-events.py" --secrets "$out/tests-events.jsonl" "$out/tests-simulator.log" \
  "$container/Library/Application Support/logs" || status=1
# After the tests picked and shared files: the Files app shows all that is in Documents.
python3 -I "$here/check-events.py" --documents "$container/Documents" || status=1

# The report of the crash above is to be there before ci/sim-smoke.sh starts the app: while macOS is at its first one, it
# wrote none of a later crash within 10 minutes (run 53118334058, attempt 3). Whether it comes does not matter here.
if [ "$(uname -m)" = x86_64 ]; then
  python3 -I "$here/check-events.py" --wait-reported "$HOME/Library/Logs/DiagnosticReports" \
    --log "$out/tests-simulator.log" --timeout "$((reports_until - SECONDS))" || true
fi

{
  echo "## Swift の試験（app/Tests）"
  echo
  echo "通った試験：$(grep -cE '^Test Case .* passed' "$out/tests.log")、落ちた試験：$(grep -cE '^Test Case .* failed' "$out/tests.log")"
  if [ -f "$out/page-facts.json" ]; then
    echo
    echo "シミュレーターの WKWebView で測ったこと："
    echo
    echo '```json'
    cat "$out/page-facts.json"
    echo
    echo '```'
  fi
} >> "${GITHUB_STEP_SUMMARY:-/dev/stdout}"
exit $status
