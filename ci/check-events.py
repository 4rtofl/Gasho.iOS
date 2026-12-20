# SPDX-FileCopyrightText: 2026 4rtofl
#
# SPDX-License-Identifier: MPL-2.0

"""Checks what the prototype told its shell on the simulator (4rtofl/Gasho.iOS#2).

The shell (app/Sources/EventLog.swift) writes one JSON object a line to Documents/events.jsonl: each message the page
sent it, and what it did with it. This reads that file and checks the completion conditions that CI can see:

- 1: the page told the shell it drew its first frame (`first-frame`). sim-smoke.sh waits for it before the screenshot.
- 2: the page drew the tree of parts the plugin's component returned, and said how many it drew (`report.plugin`): as
  many as the component returned, and as many as plugin/src/lib.rs builds (EXPECTED_PLUGIN_PARTS).
- 3: the page wrote a value with the Keychain adapter; the shell wrote it to the Keychain (`keychain-set`), read it
  back (`keychain-get`), and the page got that same value back (`report.keychain.read`).
- Then, launched with `-GashoExercise`, the page hovers over its screen, moves the focus with Tab (the focus rings) and
  scrolls, with synthetic events (`exercise`); nothing may go wrong while it does (no `page-error`: a panic in the
  wasm module, such as egpui's clock before ci/patch-egpui.sh, comes back as one).

  check-events.py <events.jsonl> [--wait first-frame|report] [--timeout SECONDS]

With --wait, it waits (up to --timeout) for an event of that name and fails if none comes; without it, it checks the
conditions and prints a Markdown summary of what it saw. It exits 1 when a check fails.
"""

import argparse
import json
import pathlib
import sys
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


def check(path):
    events = read_events(path)
    failures = []
    lines = ["## シミュレーターで確かめたこと", ""]

    first_frames = find(events, "first-frame")
    if first_frames:
        frame = first_frames[0]
        lines.append(
            f"- 1. 最初の絵の知らせ：あり（アプリの起動から {frame.get('sinceLaunchMs')} ms、"
            f"ページの読み込みから {frame.get('sinceNavigationMs')} ms）"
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
        ]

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

    for name in ("navigation-failed", "web-process-terminated", "page-error"):
        for event in find(events, name):
            failures.append(f"{name}: {json.dumps(event, ensure_ascii=False)}")
            lines.append(f"- **{name}**：{json.dumps(event, ensure_ascii=False)}")

    print("\n".join(lines))
    for failure in failures:
        print(f"::error::{failure}", file=sys.stderr)
    return 1 if failures else 0


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("events", type=pathlib.Path)
    parser.add_argument("--wait", choices=["first-frame", "report", "exercise"])
    parser.add_argument("--timeout", type=float, default=120)
    args = parser.parse_args()
    if args.wait:
        return wait(args.events, args.wait, args.timeout)
    return check(args.events)


if __name__ == "__main__":
    sys.exit(main())
