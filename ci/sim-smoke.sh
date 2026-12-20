#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 4rtofl
#
# SPDX-License-Identifier: MPL-2.0

# Starts the prototype on an iPhone simulator, waits for the page to say GPUI opened its window and asked for its first
# frame, then for the values it shows (the plugin's parts and the Keychain round trip) and a frame drawn at the
# screen's size, takes a screenshot and checks what the page said
# (ci/check-events.py). With -GashoExercise, the page then hovers, moves the focus with Tab and scrolls by itself, and
# the screenshot waits for that too. Fails when GPUI's first frame does not come in FIRST_FRAME_TIMEOUT seconds, or a
# check fails.
#
#   sim-smoke.sh <GashoCanary.app> <output folder>
#
# The output folder gets the screenshots (simulator.png, and simulator-exercised.png after the page touched itself), the
# shell's events (events.jsonl), its stdout and stderr, the simulator's log of the app and of WebKit, the crash reports
# written meanwhile (crash-reports/), and the device it ran on. They are kept as an Artifact.
#
# On GitHub's runners the simulator's Metal host crashes on WebGL's draws, so the screen stays blank; check-events.py
# then warns that the drawing is to be seen on a device rather than failing, but
# only when the crash reports show that bug.
set -uo pipefail
app="$1"
mkdir -p "$2"
out="$(cd "$2" && pwd)"
here="$(cd "$(dirname "$0")" && pwd)"
bundle=io.github.fourrtofl.gasho.canary
first_frame_timeout="${FIRST_FRAME_TIMEOUT:-180}"
report_timeout="${REPORT_TIMEOUT:-60}"

# The newest iOS runtime's first iPhone.
udid=$(xcrun simctl list devices available -j | python3 -I -c '
import json, sys
devices = json.load(sys.stdin)["devices"]
for runtime in sorted(devices, reverse=True):
    if ".iOS-" not in runtime:
        continue
    for device in devices[runtime]:
        if device["name"].startswith("iPhone"):
            print(device["udid"])
            sys.exit(0)
sys.exit(1)
') || { echo "::error::No iPhone simulator is available"; exit 1; }
xcrun simctl boot "$udid" 2>/dev/null || true
xcrun simctl bootstatus "$udid" -b
# Crash reports newer than this are the run's (the simulator's processes write theirs on the Mac's side).
touch "$out/.started"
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

xcrun simctl launch --terminate-running-process \
  --stdout="$out/stdout.log" --stderr="$out/stderr.log" "$udid" "$bundle" -GashoExercise

status=0
# Condition 1: the screenshot is taken only after the page says GPUI opened its window and asked for its first frame.
# Conditions 2 and 3: then the page reports once the plugin's parts are in GPUI's tree and the Keychain value came
# back. Neither waits for a frame on the screen: on GitHub's runners the simulator's Metal host crashes on WebGL's
# draws (check-events.py, simulator_metal_bug).
if python3 -I "$here/check-events.py" "$events" --wait gpui-frame --timeout "$first_frame_timeout"; then
  python3 -I "$here/check-events.py" "$events" --wait report --timeout "$report_timeout" || status=1
  # Condition 1: a frame drawn at the screen's size, if it comes; then the screenshot.
  python3 -I "$here/check-events.py" "$events" --wait first-frame --timeout 15 --optional || true
  sleep 1
  xcrun simctl io "$udid" screenshot "$out/simulator.png" || status=1
  # Hover, focus rings and scrolling: what calls egpui's clock (ci/patch-egpui.sh) at run time. The page starts 4 s
  # after its report (web/index.js, `exercise`).
  python3 -I "$here/check-events.py" "$events" --wait exercise --timeout "$report_timeout" || status=1
  sleep 1
  xcrun simctl io "$udid" screenshot "$out/simulator-exercised.png" || status=1
else
  status=1
  xcrun simctl io "$udid" screenshot "$out/simulator.png" || true
fi

# The page's timeline of the canvas, 12 s after the first frame (web/index.js, `sampleTimeline`): only a clue.
if grep -q '"first-frame"' "$events" 2>/dev/null; then
  python3 -I "$here/check-events.py" "$events" --wait timeline --timeout 20 --optional || true
fi
cp "$events" "$out/events.jsonl" 2>/dev/null || echo "(no events)" > "$out/events.jsonl"
kill "$log_pid" 2>/dev/null || true
xcrun simctl terminate "$udid" "$bundle" 2>/dev/null || true

# The crash reports the run made: WebKit's GPU process's, and the simulator's Metal host's on the Mac's side. They are
# written a while after the crash (50 s in run 50630252357): when WebKit's GPU process crashed, wait up to 180 s for
# the Metal host's report, then a little more for the others.
reports="$HOME/Library/Logs/DiagnosticReports"
if grep -q "gpuProcessExited: reason=Crash" "$out/simulator.log"; then
  for _ in $(seq 180); do
    if find "$reports" -type f -newer "$out/.started" -name 'SimMetalHost*.ips' 2>/dev/null | grep -q .; then
      break
    fi
    sleep 1
  done
  sleep 15
fi
mkdir -p "$out/crash-reports"
find "$reports" -type f -newer "$out/.started" \( -name '*.ips' -o -name '*.crash' \) \
  -exec cp {} "$out/crash-reports/" \; 2>/dev/null || true

summary="${GITHUB_STEP_SUMMARY:-/dev/stdout}"
python3 -I "$here/check-events.py" "$out/events.jsonl" --log "$out/simulator.log" --crash-folder "$out/crash-reports" \
  --screenshot "$out/simulator.png" --screenshot "$out/simulator-exercised.png" >> "$summary" || status=1
python3 -I "$here/check-events.py" --crash-reports "$out/crash-reports" >> "$summary" || true
exit $status
