#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 4rtofl
#
# SPDX-License-Identifier: MPL-2.0

# Starts the prototype twice on an iPhone simulator: first until it has saved its settings, then waits for the page to
# say it started its wasm module and to report the plugin's parts and the Keychain round trip, then for GPUI's window
# and first frame and a frame drawn at the screen's size, takes a screenshot and checks what the page said
# (ci/check-events.py). With -GashoExercise, the page then hovers, moves the focus with Tab and scrolls by itself, and
# the screenshot waits for that too. Fails when `main` or the report does not come in time, or a check fails.
#
#   sim-smoke.sh <GashoCanary.app> <output folder>
#
# The output folder gets the screenshots (simulator.png, and simulator-exercised.png after the page touched itself), the
# shell's events (events.jsonl, and events-first-launch.jsonl), its stdout and stderr, the simulator's log of the app
# and of WebKit, the crash reports written meanwhile (crash-reports/), and the device it ran on. They are kept as an
# Artifact.
#
# On GitHub's runners the simulator's Metal host crashes on WebGL's draws, so the screen stays blank; check-events.py
# then warns that the drawing is to be seen on a device rather than failing, but
# only when the crash reports show that bug.
set -uo pipefail
app="$1"
mkdir -p "$2"
out="$(cd "$2" && pwd)"
here="$(cd "$(dirname "$0")" && pwd)"
bundle=org.Artofl.gasho.canary
first_frame_timeout="${FIRST_FRAME_TIMEOUT:-180}"
report_timeout="${REPORT_TIMEOUT:-60}"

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

# A first launch, up to the page's report: it saves settings, which the launch below must find (condition 7 of
# 4rtofl/Gasho.iOS#13). The app empties its events at each launch, so they are kept apart.
xcrun simctl launch "$udid" "$bundle"
python3 -I "$here/check-events.py" "$events" --wait report --timeout "$first_frame_timeout"
cp "$events" "$out/events-first-launch.jsonl" 2>/dev/null || true
xcrun simctl terminate "$udid" "$bundle"
# Not to be taken for the next launch's.
rm -f "$events"

# Crash reports newer than this are the run's (the simulator's processes write theirs on the Mac's side).
touch "$out/.started"
xcrun simctl launch --terminate-running-process \
  --stdout="$out/stdout.log" --stderr="$out/stderr.log" "$udid" "$bundle" -GashoExercise

status=0
started="$out/.started"
# Condition 1: the page started its wasm module (`main`). Conditions 2 and 3: the page reports the plugin's parts in
# its screen's model and the Keychain round trip before GPUI starts. These fail when they do not come.
python3 -I "$here/check-events.py" "$events" --wait main --timeout "$first_frame_timeout" || status=1
python3 -I "$here/check-events.py" "$events" --wait report --timeout "$report_timeout" || status=1
# Condition 1: GPUI opened its window and asked for its first frame, then a frame drawn at the screen's size, then the
# screenshot. On GitHub's runners the simulator's Metal host crashes on WebGL's draws (check-events.py,
# simulator_metal_bug), at a different moment each run: the waits stop once it has (or the page stopped), and
# check-events.py says whether what did not come matters.
if python3 -I "$here/check-events.py" "$events" --wait gpui-frame --timeout "$first_frame_timeout" --optional \
  --stop-on-crash "$started"; then
  python3 -I "$here/check-events.py" "$events" --wait first-frame --timeout 15 --optional --stop-on-crash "$started" \
    || true
  sleep 1
  xcrun simctl io "$udid" screenshot "$out/simulator.png" || status=1
  # Hover, focus rings and scrolling: what calls egpui's clock (ci/patch-egpui.sh) at run time. The page starts 4 s
  # after `gpui-frame` (web/index.js, `exercise`).
  python3 -I "$here/check-events.py" "$events" --wait exercise --timeout "$report_timeout" --optional \
    --stop-on-crash "$started" || true
  sleep 1
  xcrun simctl io "$udid" screenshot "$out/simulator-exercised.png" || status=1
else
  xcrun simctl io "$udid" screenshot "$out/simulator.png" || status=1
  cp "$out/simulator.png" "$out/simulator-exercised.png"
fi

# The page's timeline of the canvas, 12 s after the first frame (web/index.js, `sampleTimeline`): only a clue.
if grep -q '"first-frame"' "$events" 2>/dev/null; then
  python3 -I "$here/check-events.py" "$events" --wait timeline --timeout 20 --optional || true
fi
cp "$events" "$out/events.jsonl" 2>/dev/null || echo "(no events)" > "$out/events.jsonl"
kill "$log_pid" 2>/dev/null || true
xcrun simctl terminate "$udid" "$bundle" 2>/dev/null || true

# The crash reports the run made: WebKit's GPU process's, and the simulator's Metal host's on the Mac's side. They are
# written a while after the crash (50 s in run 50630252357): when the page did not draw at the screen's size, wait up
# to 120 s for the Metal host's report, then a little more for the others.
reports="$HOME/Library/Logs/DiagnosticReports"
if ! grep -q '"first-frame"' "$out/events.jsonl" || grep -q "gpuProcessExited: reason=Crash" "$out/simulator.log"; then
  for _ in $(seq 120); do
    if find "$reports" -type f -newer "$started" -name 'SimMetalHost*.ips' 2>/dev/null | grep -q .; then
      sleep 15
      break
    fi
    sleep 1
  done
fi
mkdir -p "$out/crash-reports"
find "$reports" -type f -newer "$started" \( -name '*.ips' -o -name '*.crash' \) \
  -exec cp {} "$out/crash-reports/" \; 2>/dev/null || true

summary="${GITHUB_STEP_SUMMARY:-/dev/stdout}"
python3 -I "$here/check-events.py" "$out/events.jsonl" --log "$out/simulator.log" --crash-folder "$out/crash-reports" \
  --screenshot "$out/simulator.png" --screenshot "$out/simulator-exercised.png" >> "$summary" || status=1
python3 -I "$here/check-events.py" --crash-reports "$out/crash-reports" >> "$summary" || true
# The token the page saves with its settings is in nothing logged.
python3 -I "$here/check-events.py" --secrets "$out/events-first-launch.jsonl" "$out/events.jsonl" "$out/stdout.log" \
  "$out/stderr.log" "$out/simulator.log" || status=1
exit $status
