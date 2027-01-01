# SPDX-FileCopyrightText: 2026 4rtofl
#
# SPDX-License-Identifier: MPL-2.0

"""Checks how the app started on the simulator (4rtofl/Gasho.iOS#14).

The shell (app/Sources/EventLog.swift) writes one JSON object a line to Documents/events.jsonl: what the page asked of
it and how it came out, `at` so many ms after the app was launched. This reads that file and checks that

- the page told that Gasho.GPUI's wasm module started (`host-running`);
- the app found the settings the tests left (`host-start` with `config` "saved"), so what is in the Keychain stays from
  one launch to the next (ci/sim-test.sh, HostStoreTests);
- the page loaded, and its process did not end;
- the app told it drew its first screen (`host-ready`) and did not stop (`host-failed`), and WebKit's GPU process did not
  crash (--log, the simulator's log).

The last needs the screen drawn: it fails the check, except when the crash reports (--crash-folder) show the simulator's
Metal bug on GitHub's runners (simulator_metal_bug). Then each is a warning, and the drawing is seen in Chromium
(ci/check-page.mjs) and on a device instead (CONTRIBUTING.md, "iPhone で確かめる").

  check-events.py <events.jsonl> [--wait host-running|host-ready] [--optional] [--stop-on-crash STARTED]
                  [--timeout SECONDS] [--log simulator.log] [--crash-folder FOLDER]
  check-events.py --wait-reported FOLDER --log simulator.log [--timeout SECONDS]
  check-events.py --crash-reports FOLDER
  check-events.py --secrets LOG...
  check-events.py --documents FOLDER

With --wait, it waits (up to --timeout) for an event of that name and fails if none comes; without it, it checks the
conditions and prints a Markdown summary of what it saw. It exits 1 when a check fails.

With --wait-reported, it waits until each of WebKit's GPU processes that crashed, by the log, has its crash report in the
folder, and exits 1 when that takes longer than --timeout.

With --secrets, it looks for SECRET in the logs instead, and fails when one has it or is not there. A log may be a
folder, for all the files in it (the run log's, app/Sources/RunLog.swift); one that ends with .gz is unpacked.

With --documents, it checks that the app's Documents has the event log and nothing else: the Files app shows what is
there.
"""

import argparse
import gzip
import json
import pathlib
import re
import sys
import time
import zlib

# In every token, cookie and setting of the Swift tests (app/Tests), and in the settings they leave for the app.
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


def wait(path, name, timeout, optional=False, crash_since=None, log=None, clock=time):
    deadline = clock.monotonic() + timeout
    while clock.monotonic() < deadline:
        events = read_events(path)
        found = find(events, name)
        if found:
            print(f"{name}: {json.dumps(found[0], ensure_ascii=False)}")
            return 0
        # With --stop-on-crash, what will not come once the app stopped, or the Metal host or WebKit's GPU process
        # crashed, is not waited for.
        if crash_since is not None and (
            find(events, "host-failed") or metal_host_crashed(crash_since) or crashed_gpu_processes(log)
        ):
            print(f"::notice::Stopped waiting for `{name}`: the app stopped, or the simulator's Metal host or WebKit's "
                  "GPU process crashed", file=sys.stderr)
            return 1
        clock.sleep(1)
    # An optional wait (--optional) only notes it: the check that follows says whether it matters.
    level = "notice" if optional else "error"
    print(f"::{level}::The page did not send `{name}` within {timeout:.0f} s", file=sys.stderr)
    return 1


def crashed_gpu_processes(log):
    """The process ids of WebKit's GPU processes that crashed, from the simulator's log."""
    if log is None or not log.exists():
        return set()
    return {int(pid) for pid in re.findall(r"gpuProcessDidExit: PID=(\d+), reason=Crash", log.read_text(errors="replace"))}


def report_body(report):
    """What a crash report says (.ips: a JSON header line, then a JSON body), or None when it cannot be read."""
    try:
        return json.loads(report.read_text(errors="replace").partition("\n")[2])
    except ValueError:
        return None


def reported(folder, log):
    """Whether each of WebKit's GPU processes that crashed has its report in the folder."""
    bodies = [report_body(report) for report in folder.glob("com.apple.WebKit.GPU*.ips")] if folder.exists() else []
    return crashed_gpu_processes(log) <= {body.get("pid") for body in bodies if body}


def wait_reported(folder, log, timeout, clock=time):
    """Waits for the reports of WebKit's GPU processes that crashed. macOS writes the first ones on a Mac minutes late
    (up to 17 in run 53142911481), and the next ones in seconds."""
    started = clock.monotonic()
    while not reported(folder, log):
        if clock.monotonic() - started >= timeout:
            print(f"::notice::A GPU process that crashed has no crash report after {timeout:.0f} s", file=sys.stderr)
            return 1
        clock.sleep(5)
    print(f"Crash reports: there after {clock.monotonic() - started:.0f} s, for {len(crashed_gpu_processes(log))} crashes")
    return 0


# The code of a process that iOS killed because it did not do something in time.
WATCHDOG = 0x8BADF00D


def started_too_slowly(body):
    """Whether the report is of an app of the simulator's own (its Calendar, MobileCal) that iOS killed as it had not
    started in time. Only its slowness: not a crash, nor a time that was up once it ran."""
    termination = body.get("termination") or {}
    reasons = " ".join(reason for reason in termination.get("reasons") or [] if isinstance(reason, str))
    return (
        ".simruntime/Contents/Resources/RuntimeRoot/Applications/" in (body.get("procPath") or "")
        and termination.get("namespace") == "FRONTBOARD"
        and termination.get("code") == WATCHDOG
        and re.search(r"WatchdogEvent: (process-launch|scene-create)\b", reasons) is not None
    )


def simulator_metal_bug(folder, log=None):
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

    On the Intel ones the Metal host stays, and WebKit's GPU process itself dereferences null in the simulator's driver as
    it draws with a shader (MTLSimIndirectArgumentBufferLayout, from ANGLE's newArgumentEncoderWithBufferIndex): run
    51656689568, the same frames for Gasho.GPUI's page and for plain WebGL2 pages that draw one triangle, and no crash
    for a page that only clears. Counted as that bug only when each GPU process that crashed, by the log, has its own
    report and it shows that null, so that neither a crash without a report nor a report of an earlier launch passes.
    There Spotlight and others of the system's also abort, whatever the page draws, on an assert of Metal's loader
    (MTLLoader sliceIDForDevice): that explains nothing, and does not matter either. Nor does an app of the simulator's
    own that did not start in time on a slow Mac (started_too_slowly; MobileCal in run 53142911481).
    """
    reports = sorted(folder.glob("*.ips")) if folder and folder.exists() else []
    named = []
    host = False
    explained = set()
    for report in reports:
        name = report.name
        # The app and the page must not crash, whatever the reason.
        if name.startswith(("GashoCanary", "com.apple.WebKit.WebContent")):
            return []
        body = report_body(report)
        if body is None:
            return []
        threads = body.get("threads") or []
        faulting = body.get("faultingThread")
        frames = threads[faulting].get("frames") or [] if isinstance(faulting, int) and faulting < len(threads) else []
        images = body.get("usedImages") or []
        each = [
            f"{images[frame['imageIndex']].get('name', '') if 0 <= frame.get('imageIndex', -1) < len(images) else ''}"
            f":{frame.get('symbol', '')}"
            for frame in frames
        ]
        places = " ".join(each)
        exception = body.get("exception") or {}
        if name.startswith("SimMetalHost"):
            assertion = "MTLReportFailure" in places and (
                "argumentEncoderSetValues" in places or "AppleParavirtGPU" in places
            )
            null = exception.get("type") == "EXC_BAD_ACCESS" and "MTLSimApplicationContext::" in places
            host = True
            known = assertion or null
        elif (
            name.startswith("com.apple.WebKit.GPU")
            and exception.get("type") == "EXC_BAD_ACCESS"
            and each
            and each[0].startswith("MTLSimDriver:-[MTLSimIndirectArgumentBufferLayout initWithDevice:")
        ):
            explained.add(body.get("pid"))
            known = True
        elif not name.startswith("com.apple.WebKit") and "+[MTLLoader sliceIDForDevice:" in places:
            known = "MTLReportFailure" in places
        elif not name.startswith("com.apple.WebKit") and started_too_slowly(body):
            known = True
        else:
            # Any other process using the simulator's Metal (WebKit's GPU process, iconservicesagent) aborts on the
            # lost connection to the host.
            known = "MTLSimulator_encountered_XPC_error" in places
        if not known:
            return []
        named.append(name)
    crashed = crashed_gpu_processes(log)
    return named if host or (crashed and crashed <= explained) else []


def check(path, log, crash_folder=None):
    events = read_events(path)
    failures = []
    # What needs the screen drawn: failures, unless the simulator's Metal bug explains them.
    drawing = []
    lines = ["## シミュレーターで確かめたこと", ""]

    def at(name):
        found = find(events, name)
        return f"あり（アプリの起動から {found[0].get('at')} ms）" if found else None

    running = at("host-running")
    lines.append(f"- wasm が動き始めた知らせ（`host-running`）：{running or '**無い**'}")
    if not running:
        failures.append("the page never said that the wasm module started (`host-running`)")

    kept = any(event.get("config") == "saved" for event in find(events, "host-start"))
    lines.append(f"- 前に保存した設定：{'残っていた' if kept else '**残っていない**'}")
    if not kept:
        failures.append("the settings saved before the app was launched were not there (`host-start`)")

    ready = at("host-ready")
    lines.append(f"- 最初の画面を描いた知らせ（`host-ready`）：{ready or '**無い**'}")
    if not ready:
        drawing.append("the app never said that it drew its first screen (`host-ready`)")

    failed = at("host-failed")
    if failed:
        event = find(events, "host-failed")[0]
        why = " ".join(event[key] for key in ("place", "reason") if event.get(key)) or "わけの記録は無い"
        lines.append(f"- **アプリが止まった知らせ（`host-failed`）**：{failed}。わけ：`{why}`（画面は Artifact の simulator.png）")
        drawing.append(f"the app stopped (`host-failed`; simulator.png shows its screen): {why}")

    crashes = gpu_crashes(log)
    if crashes:
        lines.append(f"- **WebKit の GPU の process が落ちた**（{len(crashes)} 回）")
        drawing.append(f"WebKit's GPU process crashed: {crashes[0].strip()}")

    for name in ("navigation-failed", "web-process-terminated"):
        for event in find(events, name):
            lines.append(f"- **{name}**：{json.dumps(event, ensure_ascii=False)}")
            failures.append(f"{name}: {json.dumps(event, ensure_ascii=False)}")

    if drawing:
        known = simulator_metal_bug(crash_folder, log)
        if known:
            lines += [
                "",
                "> [!WARNING]",
                "> シミュレーターの Metal の不具合（WebGL の shader の draw で落ちる）のため、描画は"
                "`web` の job の Chromium と実機で見ます（CONTRIBUTING.md の「iPhone で確かめる」）。",
                f"> クラッシュの報告：{', '.join(known)}。",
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
    files = []
    for log in logs:
        inside = sorted(path for path in log.rglob("*") if path.is_file()) if log.is_dir() else [log]
        if not inside or not log.exists():
            print(f"::error::{log.name}: not there, so not looked through for secrets", file=sys.stderr)
            status = 1
            continue
        files += inside
    for log in files:
        data = log.read_bytes()
        if log.name.endswith(".gz"):
            try:
                data = gzip.decompress(data)
            except (OSError, EOFError, zlib.error) as error:
                print(f"::error::{log.name}: cannot be unpacked to look for secrets: {error}", file=sys.stderr)
                status = 1
                continue
        text = data.decode(errors="replace")
        found = [number for number, line in enumerate(text.splitlines(), 1) if SECRET in line]
        if found:
            # Not the lines themselves.
            print(f"::error::{log.name}: a token, cookie or setting is logged (lines {found[:10]})", file=sys.stderr)
            status = 1
        else:
            print(f"{log.name}: no token, cookie or setting")
    return status


def documents(folder):
    names = sorted(entry.name for entry in folder.iterdir()) if folder.exists() else []
    if names != ["events.jsonl"]:
        print(f"::error::Documents, which the Files app shows, has {names}, not events.jsonl alone", file=sys.stderr)
        return 1
    print("Documents: events.jsonl alone")
    return 0


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("events", type=pathlib.Path, nargs="?")
    parser.add_argument("--wait", choices=["host-running", "host-ready"])
    parser.add_argument("--timeout", type=float, default=120)
    parser.add_argument("--optional", action="store_true")
    # A file made when the run started: stop waiting once the Metal host has crashed since (or the app stopped).
    parser.add_argument("--stop-on-crash", type=pathlib.Path)
    parser.add_argument("--log", type=pathlib.Path)
    parser.add_argument("--crash-reports", type=pathlib.Path)
    # With a check: the crash reports to tell the simulator's Metal bug by (simulator_metal_bug).
    parser.add_argument("--crash-folder", type=pathlib.Path)
    parser.add_argument("--wait-reported", type=pathlib.Path)
    parser.add_argument("--secrets", type=pathlib.Path, nargs="+")
    parser.add_argument("--documents", type=pathlib.Path)
    args = parser.parse_args()
    if args.documents:
        return documents(args.documents)
    if args.secrets:
        return secrets(args.secrets)
    if args.wait_reported:
        return wait_reported(args.wait_reported, args.log, args.timeout)
    if args.crash_reports:
        return crash_reports(args.crash_reports)
    if args.wait:
        return wait(args.events, args.wait, args.timeout, args.optional, args.stop_on_crash, args.log)
    return check(args.events, args.log, args.crash_folder)


if __name__ == "__main__":
    sys.exit(main())
