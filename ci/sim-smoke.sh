#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 4rtofl
#
# SPDX-License-Identifier: MPL-2.0

# Starts the prototype on an iPhone simulator, waits for the page to tell the shell it drew its first frame, then for the
# values it shows (the plugin's parts and the Keychain round trip), takes a screenshot and checks what the page said
# (ci/check-events.py). With -GashoExercise, the page then hovers, moves the focus with Tab and scrolls by itself, and
# the screenshot waits for that too. Fails when the first frame does not come in FIRST_FRAME_TIMEOUT seconds, or a check
# fails.
#
#   sim-smoke.sh <GashoCanary.app> <output folder>
#
# The output folder gets the screenshots (simulator.png, and simulator-exercised.png after the page touched itself), the
# shell's events (events.jsonl), its stdout and stderr, the simulator's log of the app and of WebKit, the crash reports
# written meanwhile (crash-reports/), and the device it ran on. They are kept as an Artifact.
#
# Then, to tell the simulator from GPUI when the screen stays blank, two comparisons that never fail the job, in
# experiments/: pages of plain WebGL2 without GPUI (web/control.html: clears only; web/control-draw.html: a shader with
# a uniform block, drawn with drawArrays and with drawArraysInstanced), and GPUI's page with the device pixel ratio set
# to 1 (a canvas a ninth of the size). Each gets its screenshot, events and the GPU process's crashes in the summary.
set -uo pipefail
app="$1"
mkdir -p "$2"
out="$(cd "$2" && pwd)"
here="$(cd "$(dirname "$0")" && pwd)"
bundle=io.github.fourrtofl.gasho.canary
first_frame_timeout="${FIRST_FRAME_TIMEOUT:-180}"
report_timeout="${REPORT_TIMEOUT:-60}"

# The newest iOS runtime's first iPhone, or that of the runtime SIM_RUNTIME names (such as 26.4).
udid=$(xcrun simctl list devices available -j | SIM_RUNTIME="${SIM_RUNTIME:-}" python3 -I -c '
import json, os, sys
devices = json.load(sys.stdin)["devices"]
wanted = os.environ["SIM_RUNTIME"].replace(".", "-")
for runtime in sorted(devices, reverse=True):
    if ".iOS-" not in runtime or (wanted and not runtime.endswith(f".iOS-{wanted}")):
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
# Condition 1: the screenshot is taken only after the page says it drew its first frame.
if python3 -I "$here/check-events.py" "$events" --wait first-frame --timeout "$first_frame_timeout"; then
  # Conditions 2 and 3: the page reports once it has drawn the plugin's parts and the Keychain value came back.
  python3 -I "$here/check-events.py" "$events" --wait report --timeout "$report_timeout" || status=1
  # Let the frame with the reported values reach the screen. The page waits 4 s after its report before it touches
  # anything (web/index.js, `exercise`).
  sleep 1
  xcrun simctl io "$udid" screenshot "$out/simulator.png" || status=1
  # Hover, focus rings and scrolling: what calls egpui's clock (ci/patch-egpui.sh) at run time.
  python3 -I "$here/check-events.py" "$events" --wait exercise --timeout "$report_timeout" || status=1
  sleep 1
  xcrun simctl io "$udid" screenshot "$out/simulator-exercised.png" || status=1
else
  status=1
  xcrun simctl io "$udid" screenshot "$out/simulator.png" || true
fi

# The page's timeline of the canvas, 12 s after the first frame (web/index.js, `sampleTimeline`): only a clue.
python3 -I "$here/check-events.py" "$events" --wait timeline --timeout 20 || true
cp "$events" "$out/events.jsonl" 2>/dev/null || echo "(no events)" > "$out/events.jsonl"
kill "$log_pid" 2>/dev/null || true

summary="${GITHUB_STEP_SUMMARY:-/dev/stdout}"
python3 -I "$here/check-events.py" "$out/events.jsonl" --log "$out/simulator.log" \
  --screenshot "$out/simulator.png" --screenshot "$out/simulator-exercised.png" >> "$summary" || status=1

xcrun simctl terminate "$udid" "$bundle" 2>/dev/null || true

# Runs the app once more with the given arguments, waits for the event, and keeps what it saw in experiments/<name>.
experiment() {
  local name="$1" wait_for="$2"
  shift 2
  local folder="$out/experiments/$name"
  mkdir -p "$folder"
  rm -f "$events"
  xcrun simctl spawn "$udid" log stream --style compact --level default \
    --predicate 'process == "GashoCanary" OR process CONTAINS "WebContent" OR process CONTAINS "GPU"' \
    > "$folder/simulator.log" 2>&1 &
  local pid=$!
  xcrun simctl launch --terminate-running-process "$udid" "$bundle" "$@" > /dev/null
  python3 -I "$here/check-events.py" "$events" --wait "$wait_for" --timeout 60 || true
  sleep 1
  xcrun simctl io "$udid" screenshot "$folder/simulator.png" || true
  cp "$events" "$folder/events.jsonl" 2>/dev/null || echo "(no events)" > "$folder/events.jsonl"
  kill "$pid" 2>/dev/null || true
  xcrun simctl terminate "$udid" "$bundle" 2>/dev/null || true
  python3 -I "$here/check-events.py" "$folder/events.jsonl" --experiment "$name" --log "$folder/simulator.log" \
    --screenshot "$folder/simulator.png" >> "$summary" || true
}
experiment control control -GashoPage control.html
experiment control-draw-arrays control -GashoPage "control-draw.html?mode=arrays"
experiment control-draw-instanced control -GashoPage "control-draw.html?mode=instanced"
experiment dpr1 timeline -GashoDevicePixelRatio 1

# The crash reports the run made, WebKit's GPU process's among them.
mkdir -p "$out/crash-reports"
find "$HOME/Library/Logs/DiagnosticReports" -type f -newer "$out/.started" \( -name '*.ips' -o -name '*.crash' \) \
  -exec cp {} "$out/crash-reports/" \; 2>/dev/null || true
python3 -I "$here/check-events.py" --crash-reports "$out/crash-reports" >> "$summary" || true
exit $status
