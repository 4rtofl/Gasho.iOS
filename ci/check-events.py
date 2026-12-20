# SPDX-FileCopyrightText: 2026 4rtofl
#
# SPDX-License-Identifier: MPL-2.0

"""Checks what the prototype told its shell on the simulator (4rtofl/Gasho.iOS#2).

The shell (app/Sources/EventLog.swift) writes one JSON object a line to Documents/events.jsonl: each message the page
sent it, and what it did with it. This reads that file and checks the completion conditions that CI can see:

- 1: the page told the shell it drew its first frame (`first-frame`). sim-smoke.sh waits for it before the screenshot.
  The frame counts only when it was drawn at the screen's size: the canvas's backing is its CSS size times the device
  pixel ratio (`first-frame.canvas`), not the 1x1 GPUI starts with, the context is not lost, and more than
  MIN_CANVAS_DRAWN of the canvas, read back right after the frame, differs from its ground (not the ground alone).
- 2: the page drew the tree of parts the plugin's component returned, and said how many it drew (`report.plugin`): as
  many as the component returned, and as many as plugin/src/lib.rs builds (EXPECTED_PLUGIN_PARTS).
- 3: the page wrote a value with the Keychain adapter; the shell wrote it to the Keychain (`keychain-set`), read it
  back (`keychain-get`), and the page got that same value back (`report.keychain.read`).
- Then, launched with `-GashoExercise`, the page hovers over its screen, moves the focus with Tab (the focus rings) and
  scrolls, with synthetic events (`exercise`); nothing may go wrong while it does (no `page-error`: a panic in the
  wasm module, such as egpui's clock before ci/patch-egpui.sh, comes back as one).

It also checks what the events cannot tell: that the screenshots show a drawn screen, not a blank one (--screenshot,
read with macOS's sips), and that WebKit's GPU process did not crash (--log, the simulator's log), which leaves the
canvas blank while the page goes on.

  check-events.py <events.jsonl> [--wait first-frame|report|exercise] [--timeout SECONDS]
                  [--screenshot PNG]... [--log simulator.log]

With --wait, it waits (up to --timeout) for an event of that name and fails if none comes; without it, it checks the
conditions and prints a Markdown summary of what it saw. It exits 1 when a check fails.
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


def wait(path, name, timeout):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        found = find(read_events(path), name)
        if found:
            print(f"{name}: {json.dumps(found[0], ensure_ascii=False)}")
            return 0
        time.sleep(1)
    print(f"::error::The page did not send `{name}` within {timeout:.0f} s", file=sys.stderr)
    return 1


def check(path, screenshots, log):
    events = read_events(path)
    failures = []
    lines = ["## シミュレーターで確かめたこと", ""]

    for shot in screenshots:
        if not shot.exists():
            failures.append(f"{shot.name}: no screenshot")
            lines.append(f"- 画面 {shot.name}：**無い**")
            continue
        share, drawn = screenshot_drawn(shot)
        ok = share >= MIN_DRAWN
        if not ok:
            failures.append(
                f"{shot.name}: {drawn} pixels ({share:.2%}) below the status bar differ from the ground; the screen is blank"
            )
        lines.append(
            f"- 画面 {shot.name}：背景と違う画素 {drawn}（{share:.1%}。{MIN_DRAWN:.0%} 以上で描けている）"
            f"{'' if ok else ' **何も描かれていない**'}"
        )

    crashes = gpu_crashes(log)
    if crashes:
        failures.append(f"WebKit's GPU process crashed: {crashes[0].strip()}")
        lines.append(f"- **WebKit の GPU の process が落ちた**（{len(crashes)} 回）")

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
            failures.append(f"1: the first frame was drawn at {backing}, not the screen's {expected} (CSS {css} x {ratio})")
        if canvas.get("contextLost"):
            failures.append("1: the context was lost when the first frame came")
        drawn = (canvas.get("drawn") or {}).get("share") or 0
        if drawn < MIN_CANVAS_DRAWN:
            failures.append(f"1: only {drawn:.2%} of the canvas differs from its ground at the first frame")
        lines.append(
            f"- 1. 最初の絵の知らせ：あり（アプリの起動から {frame.get('sinceLaunchMs')} ms、"
            f"ページの読み込みから {frame.get('sinceNavigationMs')} ms、canvas {backing[0]}×{backing[1]}"
            f"{'' if sized else f' **画面の大きさ {expected[0]}×{expected[1]} でない**'}）"
        )
    else:
        failures.append("1: the page never sent `first-frame`")
        lines.append("- 1. 最初の絵の知らせ：**無い**")

    reports = find(events, "report")
    report = reports[-1] if reports else None
    if report is None:
        failures.append("2, 3: the page never sent `report`")
        lines.append("- 2・3. 画面に出す値の知らせ：**無い**")
    else:
        plugin = report.get("plugin") or {}
        returned, drawn = plugin.get("returned"), plugin.get("drawn")
        ok = returned == drawn == EXPECTED_PLUGIN_PARTS
        if not ok:
            failures.append(
                f"2: the component returned {returned} parts and the page drew {drawn}; "
                f"expected {EXPECTED_PLUGIN_PARTS} for both"
            )
        if plugin.get("error"):
            failures.append(f"2: the plugin failed: {plugin['error']}")
        lines.append(
            f"- 2. プラグインの部品：component が返したのは {returned}、GPUI が描いたのは {drawn}"
            f"（期待は {EXPECTED_PLUGIN_PARTS}）{'' if ok else ' **違う**'}"
        )

        sets = find(events, "keychain-set")
        gets = find(events, "keychain-get")
        keychain = report.get("keychain") or {}
        wrote = sets[-1].get("value") if sets else None
        stored = sets[-1].get("status") if sets else None
        read = gets[-1].get("value") if gets else None
        returned_to_page = keychain.get("read")
        ok = (
            wrote is not None
            and stored == 0
            and wrote == read == returned_to_page == keychain.get("wrote")
        )
        if not ok:
            failures.append(
                f"3: the Keychain round trip did not match: page wrote {keychain.get('wrote')!r}, "
                f"shell wrote {wrote!r} (OSStatus {stored}), shell read {read!r}, page got {returned_to_page!r}"
            )
        lines.append(
            f"- 3. Keychain：ページが書いた {keychain.get('wrote')!r}、殻が書いた {wrote!r}（OSStatus {stored}）、"
            f"殻が読んだ {read!r}、ページに戻った {returned_to_page!r}{'' if ok else ' **違う**'}"
        )

        lines += [
            "",
            "画面に出した値（完了の条件 5。試験にしない）：",
            "",
            f"- 描画の方式：{report.get('backend')}",
            f"- secure context：{report.get('secureContext')}（navigator.gpu：{report.get('webgpu')}、"
            f"crossOriginIsolated：{report.get('crossOriginIsolated')}）",
            f"- wasm のメモリー：{report.get('wasmMemoryBytes')} B",
            f"- 字体の読み込み：{report.get('fontLoadMs')} ms",
            f"- WebGPU を使わなかったわけ：{report.get('webgpuError') or 'なし'}",
        ]
        console = report.get("console") or []
        if console:
            lines += ["", "ページの console（警告と誤り）：", "", "```", *console, "```"]

    exercises = find(events, "exercise")
    if exercises:
        exercise = exercises[-1].get("exercise") or {}
        steps = exercise.get("steps") or []
        ok = steps == ["hover", "focus", "scroll"]
        if not ok:
            failures.append(f"exercise: the page did {steps}, not hover, focus and scroll")
        lines.append(
            f"- 触る：{'・'.join(steps) or 'なし'}（{exercise.get('ms')} ms）{'' if ok else ' **足りない**'}"
        )
    else:
        failures.append("exercise: the page never said it hovered, moved the focus and scrolled")
        lines.append("- 触る：**知らせが無い**")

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
            failures.append(f"{name}: {json.dumps(event, ensure_ascii=False)}")
            lines.append(f"- **{name}**：{json.dumps(event, ensure_ascii=False)}")

    print("\n".join(lines))
    for failure in failures:
        print(f"::error::{failure}", file=sys.stderr)
    return 1 if failures else 0


def gpu_crashes(log):
    if log is None or not log.exists():
        return []
    return [line for line in log.read_text(errors="replace").splitlines() if "gpuProcessExited: reason=Crash" in line]


def experiment(path, name, screenshots, log):
    """A comparison run (ci/sim-smoke.sh, `experiment`): what it saw, for the summary. It never fails."""
    events = read_events(path)
    titles = {
        "control": "WebGL2 で塗るだけの対照のページ（GPUI なし）",
        "control-draw-arrays": "WebGL2 で uniform block の shader を drawArrays する対照（GPUI なし）",
        "control-draw-instanced": "WebGL2 で uniform block の shader を drawArraysInstanced する対照（GPUI なし）",
        "dpr1": "GPUI のページを DPR 1 で",
    }
    lines = ["", f"### 比べ：{titles.get(name, name)}", ""]
    for shot in screenshots:
        if shot.exists():
            share, drawn = screenshot_drawn(shot)
            lines.append(f"- 画面：背景と違う画素 {drawn}（{share:.1%}）{'描けている' if share >= MIN_DRAWN else '**何も描かれていない**'}")
        else:
            lines.append("- 画面：**撮れなかった**")
    crashes = gpu_crashes(log)
    lines.append(f"- WebKit の GPU の process：{'**落ちた**（' + str(len(crashes)) + ' 回）' if crashes else '落ちなかった'}")
    shown = ("control", "first-frame", "timeline", "page-error", "web-process-terminated")
    for event in events:
        if event.get("event") in shown:
            lines.append(f"- `{event.get('event')}`：`{json.dumps(event, ensure_ascii=False)[:1500]}`")
    print("\n".join(lines))
    return 0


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


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("events", type=pathlib.Path, nargs="?")
    parser.add_argument("--wait", choices=["first-frame", "report", "exercise", "timeline", "control"])
    parser.add_argument("--timeout", type=float, default=120)
    parser.add_argument("--screenshot", type=pathlib.Path, action="append", default=[])
    parser.add_argument("--log", type=pathlib.Path)
    parser.add_argument("--experiment")
    parser.add_argument("--crash-reports", type=pathlib.Path)
    args = parser.parse_args()
    if args.crash_reports:
        return crash_reports(args.crash_reports)
    if args.experiment:
        return experiment(args.events, args.experiment, args.screenshot, args.log)
    if args.wait:
        return wait(args.events, args.wait, args.timeout)
    return check(args.events, args.screenshot, args.log)


if __name__ == "__main__":
    sys.exit(main())
