#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 4rtofl
#
# SPDX-License-Identifier: MPL-2.0

# Starts the app on an iPhone simulator, after ci/sim-test.sh: waits for the page to say that Gasho.GPUI's wasm module
# started (`host-running`), then for its first screen (`host-ready`), takes a screenshot and checks what the page said
# (ci/check-events.py). Fails when the module does not start in time, or a check fails.
#
#   sim-smoke.sh <GashoCanary.app> <output folder>
#
# The output folder gets the screenshot (simulator.png), the shell's events (events.jsonl), its stdout and stderr, the
# simulator's log of the app and of WebKit, the crash reports written meanwhile (crash-reports/), what was logged of the
# processes that ended (ended.log, only when the drawing failed), and the device it ran on. They are kept as an Artifact.
#
# On GitHub's runners the simulator's Metal host crashes on WebGL's draws, so the app draws nothing, or stops as it
# opens its window; check-events.py then warns that the drawing is to be seen on a device rather than failing, but only
# when the crash reports show that bug.
set -uo pipefail
app="$1"
mkdir -p "$2"
out="$(cd "$2" && pwd)"
here="$(cd "$(dirname "$0")" && pwd)"
bundle=org.Artofl.gasho.canary
running_timeout="${RUNNING_TIMEOUT:-180}"
ready_timeout="${READY_TIMEOUT:-60}"

udid=$("$here/sim-device.sh") || exit 1
{
  xcrun simctl list devices | grep "$udid"
  xcrun simctl list runtimes | grep -i ios
} > "$out/device.txt"
cat "$out/device.txt"

xcrun simctl install "$udid" "$app"
container=$(xcrun simctl get_app_container "$udid" "$bundle" data)
events="$container/Documents/events.jsonl"
rm -f "$events"

# The app's and WebKit's lines in the simulator's log, for when the page fails before it can say why.
xcrun simctl spawn "$udid" log stream --style compact --level debug \
  --predicate 'process == "GashoCanary" OR process CONTAINS "WebContent" OR process CONTAINS "GPU"' \
  > "$out/simulator.log" 2>&1 &
log_pid=$!

# Crash reports newer than this are the run's (the simulator's processes write theirs on the Mac's side).
touch "$out/.started"
xcrun simctl launch --terminate-running-process \
  --stdout="$out/stdout.log" --stderr="$out/stderr.log" "$udid" "$bundle"

status=0
started="$out/.started"
python3 -I "$here/check-events.py" "$events" --wait host-running --timeout "$running_timeout" || status=1
# The Metal host crashes at a different moment each run: the wait stops once it has (or the app stopped), and
# check-events.py says below whether what did not come matters.
python3 -I "$here/check-events.py" "$events" --wait host-ready --timeout "$ready_timeout" --optional \
  --stop-on-crash "$started" || true
sleep 2
xcrun simctl io "$udid" screenshot "$out/simulator.png" || status=1

python3 -I "$here/check-events.py" --documents "$container/Documents" || status=1
cp "$events" "$out/events.jsonl" 2>/dev/null || echo "(no events)" > "$out/events.jsonl"
kill "$log_pid" 2>/dev/null || true
xcrun simctl terminate "$udid" "$bundle" 2>/dev/null || true

# The crash reports the run made: WebKit's GPU process's, and the simulator's Metal host's on the Mac's side. They are
# written a while after the crash (50 s in run 50630252357): when the app did not draw its first screen, or stopped, wait
# up to 120 s for the Metal host's report, then a little more for the others.
reports="$HOME/Library/Logs/DiagnosticReports"
if ! grep -q '"host-ready"' "$out/events.jsonl" || grep -q '"host-failed"' "$out/events.jsonl" \
  || grep -q "gpuProcessExited: reason=Crash" "$out/simulator.log"; then
  for _ in $(seq 120); do
    if find "$reports" -type f -newer "$started" -name 'SimMetalHost*.ips' 2>/dev/null | grep -q .; then
      sleep 15
      break
    fi
    sleep 1
  done
  # Why the processes ended, for when no report says so: what launchd, the reporter and the Metal host logged, on the
  # Mac's side and on the simulator's, and where else reports are. Each for 60 s at most.
  ended='process == "SimMetalHost" OR process == "ReportCrash" OR process CONTAINS "osanalytics" OR
    (process BEGINSWITH "launchd" AND (eventMessage CONTAINS "WebKit.GPU" OR eventMessage CONTAINS "SimMetalHost")) OR
    (process == "kernel" AND (eventMessage CONTAINS "SimMetalHost" OR eventMessage CONTAINS "com.apple.WebKit"))'
  since="$(date -r "$started" '+%Y-%m-%d %H:%M:%S')"
  bounded() { perl -e 'alarm 60; exec @ARGV' "$@" 2>&1 | head -c 2000000; }
  {
    echo "== the Mac"
    uname -m
    bounded system_profiler SPDisplaysDataType
    bounded /usr/bin/log show --start "$since" --info --debug --style compact --predicate "$ended"
    echo "== the simulator"
    bounded xcrun simctl spawn "$udid" log show --start "$since" --info --debug --style compact --predicate "$ended"
    echo "== reports"
    find "$HOME/Library/Logs" /Library/Logs/DiagnosticReports "$HOME/Library/Developer/CoreSimulator/Devices/$udid/data/Library/Logs" \
      -type f -newer "$started" 2>/dev/null
  } > "$out/ended.log"
fi
mkdir -p "$out/crash-reports"
find "$reports" -type f -newer "$started" \( -name '*.ips' -o -name '*.crash' \) \
  -exec cp {} "$out/crash-reports/" \; 2>/dev/null || true

summary="${GITHUB_STEP_SUMMARY:-/dev/stdout}"
python3 -I "$here/check-events.py" "$out/events.jsonl" --log "$out/simulator.log" --crash-folder "$out/crash-reports" \
  >> "$summary" || status=1
python3 -I "$here/check-events.py" --crash-reports "$out/crash-reports" >> "$summary" || true
# The token in the settings the tests left is in nothing logged.
logs=("$out/events.jsonl" "$out/stdout.log" "$out/stderr.log" "$out/simulator.log")
[ ! -f "$out/ended.log" ] || logs+=("$out/ended.log")
python3 -I "$here/check-events.py" --secrets "${logs[@]}" || status=1
exit $status
