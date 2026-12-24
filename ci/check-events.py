# SPDX-FileCopyrightText: 2026 4rtofl
#
# SPDX-License-Identifier: MPL-2.0

"""Checks what the prototype told its shell on the simulator (4rtofl/Gasho.iOS#2).

The shell (app/Sources/EventLog.swift) writes one JSON object a line to Documents/events.jsonl: each message the page
sent it, and what it did with it. This reads that file and checks the completion conditions that CI can see:

- 1: the page told the shell it started its wasm module (`main`) and that GPUI opened its window and asked for its
  first frame (`gpui-frame`); sim-smoke.sh waits for them before the screenshot. Then the page tells the shell when a
  frame is drawn at the screen's size (`first-frame`). `gpui-frame` and all that follows are part of what is drawn
  (below). The frame counts only when it was drawn at the screen's size: the canvas's backing is its CSS size times the device
  pixel ratio (`first-frame.canvas`), not the 1x1 GPUI starts with, the context is not lost, and more than
  MIN_CANVAS_DRAWN of the canvas, read back right after the frame, differs from its ground (not the ground alone).
- 2: the page built the tree of parts the plugin's component returned into its screen's model (the tree before it
  goes to GPUI), and said how many (`report.plugin.modeled`, in the report it sends before GPUI starts, not waiting
  for anything drawn): as many as the component returned, and as many as plugin/src/lib.rs builds (EXPECTED_PLUGIN_PARTS).
- 3: the page saved settings through `gashoHost`, which the shell wrote to the Keychain (`host-save`); connected again,
  it got the same back (`report.keychain.matched`), and it had found those an earlier launch saved
  (`report.keychain.earlierLaunches`: sim-smoke.sh launches the app twice). The settings themselves are not logged.
- Then, launched with `-GashoExercise`, the page hovers over its screen, moves the focus with Tab (the focus rings) and
  scrolls, with synthetic events (`exercise`); nothing may go wrong while it does (no `page-error`: a panic in the
  wasm module, such as egpui's clock before ci/patch-egpui.sh, comes back as one).

It also checks what the events cannot tell: that the screenshots show a drawn screen, not a blank one (--screenshot,
read with macOS's sips), and that WebKit's GPU process did not crash (--log, the simulator's log), which leaves the
canvas blank while the page goes on.

What needs the screen drawn (`gpui-frame`, `first-frame`, the screenshots, a lost context or a panic after it,
WebKit's GPU process, the touches) fails the check, except when the crash reports (--crash-folder) show the
simulator's Metal bug on GitHub's runners (simulator_metal_bug): then each is a warning, and the drawing is seen on a
device instead (CONTRIBUTING.md, "iPhone で確かめる"). `main`, the plugin's tree and the Keychain fail it either way.

  check-events.py <events.jsonl> [--wait main|report|gpui-frame|first-frame|exercise|timeline] [--optional]
                  [--stop-on-crash STARTED] [--timeout SECONDS]
                  [--screenshot PNG]... [--log simulator.log] [--crash-folder FOLDER]
  check-events.py --crash-reports FOLDER
  check-events.py --secrets LOG...

With --wait, it waits (up to --timeout) for an event of that name and fails if none comes; without it, it checks the
conditions and prints a Markdown summary of what it saw. It exits 1 when a check fails.

With --secrets, it looks for SECRET in the logs instead, and fails when one has it or is not there.
"""

import argparse
import collections
import json
import pathlib
import struct
import subprocess
import sys
import tempfile
import time

# The parts the component returns (plugin/src/lib.rs, `render`): a heading, two lines of text, a row and its three
# chips. Change both together.
EXPECTED_PLUGIN_PARTS = 7

# In every token, cookie and setting of the prototype's page (web/index.js) and of the Swift tests (app/Tests).
SECRET = "gasho-secret"


def read_events(path):
    if not path.exists():
        return []
    events = []
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line:
            continue
        try:
            events.append(json.loads(line))
        except json.JSONDecodeError:
            # The shell may be in the middle of writing the last line.
            continue
    return events


# Below the status bar, the share of pixels that differ from the most common one (the screen's ground). A blank
# canvas, as when WebKit's GPU process crashed, has none (run 50627058638: 0); the prototype's screen, with its text,
# icons and borders, has far more than this.
MIN_DRAWN = 0.01
# The same, for the canvas the page reads back itself (`first-frame.canvas.drawn`): GPUI's screen without the status bar.
MIN_CANVAS_DRAWN = 0.005


def screenshot_drawn(path):
    """The share of drawn pixels below the status bar, in the screenshot scaled to 400 px high (sips, as BMP)."""
    with tempfile.TemporaryDirectory() as folder:
        bmp = pathlib.Path(folder) / "shot.bmp"
        subprocess.run(
            ["sips", "-s", "format", "bmp", "-Z", "400", str(path), "--out", str(bmp)],
            check=True,
            capture_output=True,
        )
        data = bmp.read_bytes()
    offset = struct.unpack_from("<I", data, 10)[0]
    width, height = struct.unpack_from("<ii", data, 18)
    step = struct.unpack_from("<H", data, 28)[0] // 8
    stride = (width * step + 3) & ~3
    rows = abs(height)
    pixels = []
    # Rows are stored bottom up when the height is positive. The status bar is the top 200 of 2622 px: skip a tenth.
    for row in range(rows):
        top_down = rows - 1 - row if height > 0 else row
        if top_down < rows // 10:
            continue
        start = offset + row * stride
        pixels += [tuple(data[start + x * step : start + x * step + 3]) for x in range(width)]
    ground = collections.Counter(pixels).most_common(1)[0][0] if pixels else (0, 0, 0)
    drawn = sum(1 for pixel in pixels if max(abs(a - b) for a, b in zip(pixel, ground)) > 24)
    return drawn / max(len(pixels), 1), drawn


def find(events, name):
    return [event for event in events if event.get("event") == name]


# Where macOS writes crash reports, the simulator's Metal host's among them.
CRASH_REPORTS = pathlib.Path.home() / "Library" / "Logs" / "DiagnosticReports"


def metal_host_crashed(since):
    """Whether the simulator's Metal host wrote a crash report after the file `since` was made."""
    if since is None or not since.exists() or not CRASH_REPORTS.exists():
        return False
    started = since.stat().st_mtime
    return any(report.stat().st_mtime > started for report in CRASH_REPORTS.glob("SimMetalHost*.ips"))


def wait(path, name, timeout, optional=False, crash_since=None):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        events = read_events(path)
        found = find(events, name)
        if found:
            print(f"{name}: {json.dumps(found[0], ensure_ascii=False)}")
            return 0
        # With --stop-on-crash, what will not come once the page stopped or the Metal host crashed is not waited for.
        if crash_since is not None and (find(events, "page-error") or metal_host_crashed(crash_since)):
            print(f"::notice::Stopped waiting for `{name}`: the page stopped or the simulator's Metal host crashed",
                  file=sys.stderr)
            return 1
        time.sleep(1)
    # An optional wait (--optional) only notes it: the check that follows says whether it matters.
    level = "notice" if optional else "error"
    print(f"::{level}::The page did not send `{name}` within {timeout:.0f} s", file=sys.stderr)
    return 1


def simulator_metal_bug(folder):
    """The crash reports that show the simulator's Metal bug, or [] when they do not all show it.

    On GitHub's macOS runners (VMs with a paravirtual GPU), the simulator's Metal host (SimMetalHost, on the Mac's side)
    crashes on any WebGL draw with a shader (run 50632255010: plain WebGL2 pages without GPUI too, on Xcode 26.2,
    26.4.1 and 26.6). It crashes first on an assert (MTLReportFailure) in the paravirtual GPU's driver
    (AppleParavirtGPUMetalIOGPUFamily, decoding argumentEncoderSetValues); the host it restarts then dereferences null
    in its handlers of the simulator's messages (MTLSimApplicationContext::newObjectCommand_DEPRECATED, deleteObject,
    newCommandQueueWithDescriptor, newFunction). WebKit's GPU process aborts on the lost connection
    (MTLSimulator_encountered_XPC_error), and so do other processes that use the simulator's Metal (iconservicesagent
    in run 50640639849). Counted as that bug only when there is a SimMetalHost report, every SimMetalHost report is one
    of those, and every other report is that abort; any other crash is not, nor is any crash of the app (GashoCanary)
    or the page (com.apple.WebKit.WebContent), the abort included. The assert's report may be missing (run
    50636644202 collected only a null in deleteObject), and so may WebKit's.
    """
    reports = sorted(folder.glob("*.ips")) if folder and folder.exists() else []
    named = []
    host = False
    for report in reports:
        name = report.name
        # The app and the page must not crash, whatever the reason.
        if name.startswith(("GashoCanary", "com.apple.WebKit.WebContent")):
            return []
        _, _, body = report.read_text(errors="replace").partition("\n")
        try:
            body = json.loads(body)
        except ValueError:
            return []
        threads = body.get("threads") or []
        faulting = body.get("faultingThread")
        frames = threads[faulting].get("frames") or [] if isinstance(faulting, int) and faulting < len(threads) else []
        images = body.get("usedImages") or []
        places = " ".join(
            f"{images[frame['imageIndex']].get('name', '') if 0 <= frame.get('imageIndex', -1) < len(images) else ''}"
            f":{frame.get('symbol', '')}"
            for frame in frames
        )
        exception = body.get("exception") or {}
        if name.startswith("SimMetalHost"):
            assertion = "MTLReportFailure" in places and (
                "argumentEncoderSetValues" in places or "AppleParavirtGPU" in places
            )
            null = exception.get("type") == "EXC_BAD_ACCESS" and "MTLSimApplicationContext::" in places
            host = True
            known = assertion or null
        else:
            # Any other process using the simulator's Metal (WebKit's GPU process, iconservicesagent) aborts on the
            # lost connection to the host.
            known = "MTLSimulator_encountered_XPC_error" in places
        if not known:
            return []
        named.append(name)
    return named if host else []


def check(path, screenshots, log, crash_folder=None):
    events = read_events(path)
    failures = []
    # What needs the screen drawn: failures, unless the simulator's Metal bug explains them (then warnings: seen on a
    # device). The rest (the page starting, the plugin's tree, the Keychain) fails either way.
    drawing = []
    lines = ["## シミュレーターで確かめたこと", ""]

    def since(event, key):
        value = event.get(key) or {}
        return f"アプリの起動から {value.get('sinceLaunchMs')} ms、ページの読み込みから {value.get('sinceNavigationMs')} ms"

    mains = find(events, "main")
    if mains:
        lines.append(f"- 1. wasm を動かし始めた知らせ（`main`）：あり（{since(mains[0], 'main')}）")
    else:
        failures.append("1: the page never said it started its wasm module (`main`)")
        lines.append("- 1. wasm を動かし始めた知らせ（`main`）：**無い**")

    gpui_frames = find(events, "gpui-frame")
    if gpui_frames:
        lines.append(f"- 1. GPUI の窓と最初の描画の知らせ（`gpui-frame`）：あり（{since(gpui_frames[0], 'gpuiFrame')}）")
    else:
        drawing.append("1: the page never said GPUI opened its window and asked for its first frame (`gpui-frame`)")
        lines.append("- 1. GPUI の窓と最初の描画の知らせ（`gpui-frame`）：**無い**")

    for shot in screenshots:
        if not shot.exists():
            failures.append(f"{shot.name}: no screenshot")
            lines.append(f"- 画面 {shot.name}：**無い**")
            continue
        share, drawn = screenshot_drawn(shot)
        ok = share >= MIN_DRAWN
        if not ok:
            drawing.append(
                f"{shot.name}: {drawn} pixels ({share:.2%}) below the status bar differ from the ground; the screen is blank"
            )
        lines.append(
            f"- 画面 {shot.name}：背景と違う画素 {drawn}（{share:.1%}。{MIN_DRAWN:.0%} 以上で描けている）"
            f"{'' if ok else ' **何も描かれていない**'}"
        )

    first_frames = find(events, "first-frame")
    if first_frames:
        frame = first_frames[0]
        canvas = frame.get("canvas") or {}
        css = canvas.get("css") or [0, 0]
        ratio = canvas.get("devicePixelRatio") or 0
        backing = canvas.get("backing") or [0, 0]
        expected = [round(side * ratio) for side in css]
        sized = backing[0] > 1 and backing[1] > 1 and all(abs(a - b) <= 2 for a, b in zip(backing, expected))
        if not sized:
            drawing.append(f"1: the first frame was drawn at {backing}, not the screen's {expected} (CSS {css} x {ratio})")
        if canvas.get("contextLost"):
            drawing.append("1: the context was lost when the first frame came")
        drawn = (canvas.get("drawn") or {}).get("share") or 0
        if drawn < MIN_CANVAS_DRAWN:
            drawing.append(f"1: only {drawn:.2%} of the canvas differs from its ground at the first frame")
        lines.append(
            f"- 画面の大きさで描いた最初の絵：あり（アプリの起動から {frame.get('sinceLaunchMs')} ms、"
            f"ページの読み込みから {frame.get('sinceNavigationMs')} ms、canvas {backing[0]}×{backing[1]}、"
            f"背景と違う画素 {drawn:.1%}"
            f"{'' if sized else f' **画面の大きさ {expected[0]}×{expected[1]} でない**'}）"
        )
    else:
        drawing.append("1: the page never sent `first-frame` (a frame drawn at the screen's size)")
        lines.append("- 画面の大きさで描いた最初の絵：**無い**")

    lost = [event for event in find(events, "diagnostics") if (event.get("diagnostics") or {}).get("when") == "context-lost"]
    if lost:
        drawing.append(f"the WebGL context was lost ({len(lost)} times)")
        lines.append("- **WebGL のコンテキストを失った**")

    crashes = gpu_crashes(log)
    if crashes:
        drawing.append(f"WebKit's GPU process crashed: {crashes[0].strip()}")
        lines.append(f"- **WebKit の GPU の process が落ちた**（{len(crashes)} 回）")

    exercises = find(events, "exercise")
    if exercises:
        exercise = exercises[-1].get("exercise") or {}
        steps = exercise.get("steps") or []
        ok = steps == ["hover", "focus", "scroll"]
        if not ok:
            drawing.append(f"exercise: the page did {steps}, not hover, focus and scroll")
        lines.append(
            f"- 触る：{'・'.join(steps) or 'なし'}（{exercise.get('ms')} ms）{'' if ok else ' **足りない**'}"
        )
    else:
        drawing.append("exercise: the page never said it hovered, moved the focus and scrolled")
        lines.append("- 触る：**知らせが無い**")

    # The early report, sent before GPUI starts: what CI checks (conditions 2 and 3).
    reports = find(events, "report")
    report = reports[0] if reports else None
    if report is None:
        failures.append("2, 3: the page never sent `report`")
        lines.append("- 2・3. 部品の数と Keychain の知らせ：**無い**")
    else:
        plugin = report.get("plugin") or {}
        returned, modeled = plugin.get("returned"), plugin.get("modeled")
        ok = returned == modeled == EXPECTED_PLUGIN_PARTS
        if not ok:
            failures.append(
                f"2: the component returned {returned} parts and the page's model holds {modeled}; "
                f"expected {EXPECTED_PLUGIN_PARTS} for both"
            )
        if plugin.get("error"):
            failures.append(f"2: the plugin failed: {plugin['error']}")
        lines.append(
            f"- 2. プラグインの部品：component が返したのは {returned}、画面のモデル（GPUI に渡す前の木）に組んだのは "
            f"{modeled}（期待は {EXPECTED_PLUGIN_PARTS}）{'' if ok else ' **違う**'}"
        )

        keychain = report.get("keychain") or {}
        saved = any(event.get("saved") for event in find(events, "host-save"))
        matched, earlier = keychain.get("matched"), keychain.get("earlierLaunches") or 0
        if not (saved and matched):
            failures.append(f"3: the settings did not come back from the Keychain: {json.dumps(keychain)}, saved: {saved}")
        if earlier < 1:
            failures.append("3: the settings an earlier launch saved were not there")
        lines.append(
            f"- 3. Keychain：保存した設定が{'そのまま戻った' if saved and matched else '**戻らない**'}。"
            f"前に起動したときの設定が{'残っていた' if earlier >= 1 else '**残っていない**'}（{earlier} 回分）"
        )

    # The values the screen shows, from the report sent after GPUI's first frame (`shown`) when there is one.
    shown = (find(events, "shown") or [None])[-1] or report
    if shown is not None:
        lines += [
            "",
            "画面に出した値（完了の条件 5。試験にしない）：",
            "",
            f"- 描画の方式：{shown.get('backend') or 'まだ（GPUI が描く前）'}",
            f"- secure context：{shown.get('secureContext')}（navigator.gpu：{shown.get('webgpu')}、"
            f"crossOriginIsolated：{shown.get('crossOriginIsolated')}）",
            f"- wasm のメモリー：{shown.get('wasmMemoryBytes')} B",
            f"- フォントの読み込み：{round(shown.get('fontLoadMs') or 0)} ms",
            f"- WebGPU を使わなかったわけ：{shown.get('webgpuError') or 'なし'}",
        ]
        console = shown.get("console") or []
        if console:
            lines += ["", "ページの console（警告と誤り）：", "", "```", *console, "```"]

    loaded = find(events, "page-loaded")
    diagnostics = [event.get("diagnostics") or {} for event in find(events, "diagnostics")]
    diagnostics += [{"timeline": event.get("timeline")} for event in find(events, "timeline")]
    if loaded or diagnostics:
        lines += ["", "<details><summary>手がかり（diagnostics）</summary>", "", "```json"]
        if loaded:
            lines.append(json.dumps({"page-loaded": loaded[-1]}, ensure_ascii=False))
        for item in diagnostics:
            lines.append(json.dumps(item, ensure_ascii=False))
        lines += ["```", "", "</details>"]

    for name in ("navigation-failed", "web-process-terminated", "page-error"):
        for event in find(events, name):
            text = json.dumps(event, ensure_ascii=False)
            lines.append(f"- **{name}**：{text[:2000]}")
            # A panic with the context already lost (wgpu cannot make its programs) comes from what is drawn.
            canvas = (event.get("diagnostics") or {}).get("canvas") or {}
            (drawing if name == "page-error" and canvas.get("contextLost") else failures).append(f"{name}: {text[:2000]}")

    if drawing:
        known = simulator_metal_bug(crash_folder)
        if known:
            lines += [
                "",
                "> [!WARNING]",
                "> シミュレーターの Metal の不具合（SimMetalHost が WebGL の shader の draw で落ちる）のため、描画は"
                "実機で見ます（CONTRIBUTING.md の「iPhone で確かめる」）。",
                f"> クラッシュの報告：{', '.join(known)}。画面は Artifact の simulator.png と simulator-exercised.png。",
            ]
            for item in drawing:
                print(f"::warning::{item} (the simulator's Metal bug: seen on a device)", file=sys.stderr)
        else:
            failures += drawing

    print("\n".join(lines))
    for failure in failures:
        print(f"::error::{failure}", file=sys.stderr)
    return 1 if failures else 0


def gpu_crashes(log):
    if log is None or not log.exists():
        return []
    return [line for line in log.read_text(errors="replace").splitlines() if "gpuProcessExited: reason=Crash" in line]


def crash_reports(folder):
    """The crash reports the run made (.ips: a JSON header line, then a JSON body), for the summary."""
    reports = sorted(folder.glob("*")) if folder.exists() else []
    lines = ["", "### クラッシュの報告", ""]
    names = [report.name for report in reports]
    for process in ("SimMetalHost", "com.apple.WebKit.GPU"):
        count = sum(1 for name in names if name.startswith(process))
        lines.append(f"- {process}：{'**' + str(count) + ' 回落ちた**' if count else '落ちなかった'}")
    if not reports:
        lines.append("- 無い（~/Library/Logs/DiagnosticReports に、この run の報告は書かれなかった）")
    for report in reports:
        text = report.read_text(errors="replace")
        header, _, body = text.partition("\n")
        try:
            body = json.loads(body)
        except ValueError:
            lines.append(f"- {report.name}（読めない）")
            continue
        exception = body.get("exception") or {}
        termination = body.get("termination") or {}
        threads = body.get("threads") or []
        faulting = body.get("faultingThread")
        images = body.get("usedImages") or []
        frames = []
        if isinstance(faulting, int) and faulting < len(threads):
            for frame in (threads[faulting].get("frames") or [])[:12]:
                image = images[frame.get("imageIndex", -1)] if 0 <= frame.get("imageIndex", -1) < len(images) else {}
                frames.append(f"{image.get('name', '?')} {frame.get('symbol', hex(frame.get('imageOffset', 0)))}")
        lines += [
            f"- {report.name}：{body.get('procName')}、{exception.get('type')} {exception.get('signal') or ''}"
            f" {exception.get('subtype') or ''}、termination {termination.get('indicator') or termination.get('code')}",
            "",
            "  ```",
            *[f"  {frame}" for frame in frames],
            *(f"  {line}" for line in (body.get("asi") or {}).get("libsystem_c.dylib", [])[:3]),
            "  ```",
        ]
    print("\n".join(lines))
    return 0


def secrets(logs):
    status = 0
    for log in logs:
        if not log.exists():
            print(f"::error::{log.name}: not there, so not looked through for secrets", file=sys.stderr)
            status = 1
            continue
        found = [number for number, line in enumerate(log.read_text(errors="replace").splitlines(), 1) if SECRET in line]
        if found:
            # Not the lines themselves.
            print(f"::error::{log.name}: a token, cookie or setting is logged (lines {found[:10]})", file=sys.stderr)
            status = 1
        else:
            print(f"{log.name}: no token, cookie or setting")
    return status


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("events", type=pathlib.Path, nargs="?")
    parser.add_argument("--wait", choices=["main", "report", "gpui-frame", "first-frame", "exercise", "timeline"])
    parser.add_argument("--timeout", type=float, default=120)
    parser.add_argument("--optional", action="store_true")
    # A file made when the run started: stop waiting once the Metal host has crashed since (or the page stopped).
    parser.add_argument("--stop-on-crash", type=pathlib.Path)
    parser.add_argument("--screenshot", type=pathlib.Path, action="append", default=[])
    parser.add_argument("--log", type=pathlib.Path)
    parser.add_argument("--crash-reports", type=pathlib.Path)
    # With a check: the crash reports to tell the simulator's Metal bug by (simulator_metal_bug).
    parser.add_argument("--crash-folder", type=pathlib.Path)
    parser.add_argument("--secrets", type=pathlib.Path, nargs="+")
    args = parser.parse_args()
    if args.secrets:
        return secrets(args.secrets)
    if args.crash_reports:
        return crash_reports(args.crash_reports)
    if args.wait:
        return wait(args.events, args.wait, args.timeout, args.optional, args.stop_on_crash)
    return check(args.events, args.screenshot, args.log, args.crash_folder)


if __name__ == "__main__":
    sys.exit(main())
