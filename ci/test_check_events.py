# SPDX-FileCopyrightText: 2026 4rtofl
#
# SPDX-License-Identifier: MPL-2.0

"""Tests of ci/check-events.py: its telling of the simulator's Metal bug from other crashes (simulator_metal_bug), and
what its check fails on when the app does not start, draws nothing or lost its settings (check), how long it waits for
the crash reports (wait_reported), and its look for tokens in the logs (secrets).

  python3 -B -I ci/test_check_events.py
"""

import contextlib
import gzip
import importlib.util
import io
import json
import pathlib
import sys
import tempfile
import unittest

sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("check_events", pathlib.Path(__file__).with_name("check-events.py"))
check_events = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check_events)


def report(folder, name, frames, exception="EXC_BAD_ACCESS", pid=1, **more):
    """Writes a crash report (.ips: a JSON header line, then a JSON body) whose faulting thread has these frames, with
    what else of the body is in `more`."""
    images = sorted({image for image, _ in frames})
    body = {
        "pid": pid,
        "exception": {"type": exception},
        "faultingThread": 0,
        "threads": [{"frames": [{"imageIndex": images.index(image), "symbol": symbol} for image, symbol in frames]}],
        "usedImages": [{"name": image} for image in images],
        **more,
    }
    (folder / name).write_text(json.dumps({"app_name": name}) + "\n" + json.dumps(body))


ASSERT = [
    ("libsystem_c.dylib", "abort"),
    ("Metal", "MTLReportFailure"),
    ("AppleParavirtGPUMetalIOGPUFamily", ""),
    ("MetalSerializer", "-[_MTLDeserializer argumentEncoderSetValues:serializedDataSize:allocator:]"),
]
DELETE_NULL = [
    ("MTLSimImplementation", "MTLSimApplicationContext::deleteObject(NSObject<OS_xpc_object>*)"),
    ("MTLSimImplementation", "invocation function for block in MTLSimulatorHandleEvent(NSObject<OS_xpc_object>*)"),
]
NEW_OBJECT_NULL = [
    ("MTLSimImplementation", "MTLSimApplicationContext::newObjectCommand_DEPRECATED(NSObject<OS_xpc_object>*)"),
]
WEBKIT_XPC = [
    ("libsystem_kernel.dylib", "abort_with_reason"),
    ("MTLSimDriver", "MTLSimulator_encountered_XPC_error(char const*, int)"),
    ("libANGLE-shared.dylib", "rx::ContextMtl::drawArraysImpl"),
]
# Run 51656689568, on an Intel Mac: Gasho.GPUI's page and a page that draws one triangle, the same frames.
LAYOUT_NULL = [
    ("MTLSimDriver", "-[MTLSimIndirectArgumentBufferLayout initWithDevice:reference:data:]"),
    ("MTLSimDriver", "-[MTLSimDevice newIndirectArgumentBufferLayoutWithStructType:]"),
    ("Metal", "-[_MTLFunction newArgumentEncoderWithBufferIndex:reflection:functionReflection:]"),
    ("libANGLE-shared.dylib", "rx::ProgramExecutableMtl::getSpecializedShader"),
]
# The same run: Spotlight, whatever page was open, also one that draws with no shader.
SLICE_ASSERT = [
    ("libsystem_c.dylib", "__assert_rtn"),
    ("Metal", "MTLReportFailure"),
    ("Metal", "+[MTLLoader sliceIDForDevice:legacyDriverVersion:airntDriverVersion:]"),
    ("RenderBox", "RB::FunctionLibrary::FunctionLibrary"),
]
UNKNOWN = [
    ("WebCore", "WebCore::GraphicsContextGL::drawArrays"),
    ("libANGLE-shared.dylib", "rx::ContextMtl::drawArraysImpl"),
]


RUNTIME = "/Library/Developer/CoreSimulator/Volumes/iOS/Runtimes/iOS 26.5.simruntime/Contents/Resources/RuntimeRoot"


def killed(folder, name="MobileCal", path=f"{RUNTIME}/Applications/MobileCal.app/MobileCal", event="scene-create",
           code=0x8BADF00D, namespace="FRONTBOARD"):
    """Writes the report of an app that iOS killed, as the simulator's Calendar in run 53142911481: it had not started
    in the time iOS gives, on a Mac that is slow."""
    reasons = [f"<RBSTerminateContext| domain:10 code:0x{code:X} explanation:{event} watchdog transgression: app<x>:1",
               "ProcessVisibility: Background", f"WatchdogEvent: {event}"]
    report(folder, f"{name}-1.ips", [("libsystem_kernel.dylib", "mach_msg2_trap")], exception="EXC_CRASH",
           procName=name, procPath=path, termination={"namespace": namespace, "code": code, "reasons": reasons})


class SimulatorMetalBug(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.folder = pathlib.Path(self.temporary.name)

    def tearDown(self):
        self.temporary.cleanup()

    def known(self):
        return check_events.simulator_metal_bug(self.folder)

    def test_only_a_null_in_delete_object_is_the_bug(self):
        # Run 50636644202: the one report collected; the assert's was not.
        report(self.folder, "SimMetalHost-2026-12-20-143125.ips", DELETE_NULL)
        self.assertEqual(self.known(), ["SimMetalHost-2026-12-20-143125.ips"])

    def test_a_null_in_new_object_command_is_the_bug(self):
        report(self.folder, "SimMetalHost-1.ips", NEW_OBJECT_NULL)
        self.assertTrue(self.known())

    def test_the_assert_with_webkit_aborting_on_the_lost_connection_is_the_bug(self):
        report(self.folder, "SimMetalHost-1.ips", ASSERT, exception="EXC_CRASH")
        report(self.folder, "com.apple.WebKit.GPU-1.ips", WEBKIT_XPC, exception="EXC_CRASH")
        self.assertEqual(len(self.known()), 2)

    def test_an_unknown_crash_of_the_metal_host_is_not(self):
        report(self.folder, "SimMetalHost-1.ips", DELETE_NULL)
        report(self.folder, "SimMetalHost-2.ips", [("Metal", "-[MTLDevice newBufferWithLength:]")])
        self.assertEqual(self.known(), [])

    def test_an_unknown_crash_of_webkit_gpu_is_not(self):
        report(self.folder, "SimMetalHost-1.ips", DELETE_NULL)
        report(self.folder, "com.apple.WebKit.GPU-1.ips", UNKNOWN, exception="EXC_CRASH")
        self.assertEqual(self.known(), [])

    def test_webkit_alone_without_a_metal_host_report_is_not(self):
        report(self.folder, "com.apple.WebKit.GPU-1.ips", WEBKIT_XPC, exception="EXC_CRASH")
        self.assertEqual(self.known(), [])

    def test_no_reports_are_not(self):
        self.assertEqual(self.known(), [])

    def test_another_process_aborting_on_the_lost_connection_is_the_bug(self):
        # Run 50640639849: iconservicesagent also uses the simulator's Metal, and aborts as WebKit's GPU process does.
        report(self.folder, "SimMetalHost-1.ips", DELETE_NULL)
        report(self.folder, "iconservicesagent-1.ips", WEBKIT_XPC, exception="EXC_CRASH")
        self.assertEqual(self.known(), ["SimMetalHost-1.ips", "iconservicesagent-1.ips"])

    def test_another_process_with_a_crash_of_its_own_is_not(self):
        report(self.folder, "SimMetalHost-1.ips", DELETE_NULL)
        report(self.folder, "MercuryPosterExtension-1.ips", UNKNOWN, exception="EXC_BAD_ACCESS")
        self.assertEqual(self.known(), [])

    def test_the_app_crashing_is_not(self):
        report(self.folder, "SimMetalHost-1.ips", DELETE_NULL)
        report(self.folder, "GashoCanary-1.ips", [("GashoCanary", "Host.userContentController")], exception="EXC_CRASH")
        self.assertEqual(self.known(), [])

    def test_the_page_aborting_on_the_lost_connection_is_not(self):
        # The app and the page must not crash, even from the Metal host.
        report(self.folder, "SimMetalHost-1.ips", DELETE_NULL)
        report(self.folder, "com.apple.WebKit.WebContent-1.ips", WEBKIT_XPC, exception="EXC_CRASH")
        self.assertEqual(self.known(), [])


class SimulatorMetalBugOnIntel(unittest.TestCase):
    """There WebKit's GPU process crashes itself, and the Metal host does not."""

    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.folder = pathlib.Path(self.temporary.name)
        self.log = self.folder / "simulator.log"
        self.crashed(18262)

    def tearDown(self):
        self.temporary.cleanup()

    def crashed(self, *pids):
        self.log.write_text("".join(f"WebProcessPool::gpuProcessDidExit: PID={pid}, reason=Crash\n" for pid in pids))

    def known(self):
        return check_events.simulator_metal_bug(self.folder, self.log)

    def test_the_null_in_the_simulators_driver_is_the_bug(self):
        report(self.folder, "com.apple.WebKit.GPU-1.ips", LAYOUT_NULL, pid=18262)
        self.assertEqual(self.known(), ["com.apple.WebKit.GPU-1.ips"])

    def test_a_report_of_another_process_than_the_one_that_crashed_is_not(self):
        # The report of a launch before, written late.
        report(self.folder, "com.apple.WebKit.GPU-1.ips", LAYOUT_NULL, pid=8169)
        self.assertEqual(self.known(), [])

    def test_a_crash_without_a_report_of_its_own_is_not(self):
        report(self.folder, "com.apple.WebKit.GPU-1.ips", LAYOUT_NULL, pid=18262)
        self.crashed(18262, 18300)
        self.assertEqual(self.known(), [])
        report(self.folder, "com.apple.WebKit.GPU-2.ips", LAYOUT_NULL, pid=18300)
        self.assertEqual(len(self.known()), 2)

    def test_a_report_while_the_log_tells_of_no_crash_is_not(self):
        report(self.folder, "com.apple.WebKit.GPU-1.ips", LAYOUT_NULL, pid=18262)
        self.crashed()
        self.assertEqual(self.known(), [])
        self.assertEqual(check_events.simulator_metal_bug(self.folder), [])

    def test_another_crash_of_webkits_gpu_process_is_not(self):
        report(self.folder, "com.apple.WebKit.GPU-1.ips", UNKNOWN, pid=18262)
        self.assertEqual(self.known(), [])
        report(self.folder, "com.apple.WebKit.GPU-1.ips", UNKNOWN + LAYOUT_NULL, pid=18262)
        self.assertEqual(self.known(), [])
        report(self.folder, "com.apple.WebKit.GPU-1.ips", LAYOUT_NULL, exception="EXC_CRASH", pid=18262)
        self.assertEqual(self.known(), [])
        report(self.folder, "com.apple.WebKit.GPU-1.ips", SLICE_ASSERT, exception="EXC_CRASH", pid=18262)
        self.assertEqual(self.known(), [])

    def test_an_assert_of_metals_loader_in_a_process_of_the_systems_does_not_matter(self):
        report(self.folder, "Spotlight-1.ips", SLICE_ASSERT, exception="EXC_CRASH")
        self.assertEqual(self.known(), [], "alone it explains nothing")
        report(self.folder, "com.apple.WebKit.GPU-1.ips", LAYOUT_NULL, pid=18262)
        self.assertEqual(len(self.known()), 2)
        report(self.folder, "Spotlight-2.ips", UNKNOWN)
        self.assertEqual(self.known(), [])

    def test_the_app_or_the_page_crashing_is_not(self):
        report(self.folder, "com.apple.WebKit.GPU-1.ips", LAYOUT_NULL, pid=18262)
        for name in ("GashoCanary-1.ips", "com.apple.WebKit.WebContent-1.ips"):
            report(self.folder, name, LAYOUT_NULL)
            self.assertEqual(self.known(), [], name)
            (self.folder / name).unlink()

    def test_an_app_of_the_simulators_that_did_not_start_in_time_does_not_matter(self):
        for event in ("scene-create", "process-launch"):
            killed(self.folder, event=event)
            self.assertEqual(self.known(), [], "alone it explains nothing")
            report(self.folder, "com.apple.WebKit.GPU-1.ips", LAYOUT_NULL, pid=18262)
            self.assertEqual(len(self.known()), 2, event)
            (self.folder / "com.apple.WebKit.GPU-1.ips").unlink()

    def test_an_app_of_the_simulators_that_did_not_start_in_time_hides_no_crash_without_a_report(self):
        killed(self.folder)
        report(self.folder, "com.apple.WebKit.GPU-1.ips", LAYOUT_NULL, pid=18262)
        self.crashed(18262, 18300)
        self.assertEqual(self.known(), [])

    def test_an_app_of_the_simulators_killed_for_another_reason_is_not(self):
        report(self.folder, "com.apple.WebKit.GPU-1.ips", LAYOUT_NULL, pid=18262)
        for other in (
            {"event": "scene-update"},  # It hung later, not as it started.
            {"code": 0xDEAD10CC},
            {"namespace": "SIGNAL"},
        ):
            killed(self.folder, **other)
            self.assertEqual(self.known(), [], other)
        report(self.folder, "MobileCal-1.ips", UNKNOWN, procPath=f"{RUNTIME}/Applications/MobileCal.app/MobileCal")
        self.assertEqual(self.known(), [], "a crash of its own")

    def test_ours_and_webkits_that_did_not_start_in_time_are_not(self):
        report(self.folder, "com.apple.WebKit.GPU-1.ips", LAYOUT_NULL, pid=18262)
        ours = "/Users/runner/Library/Developer/CoreSimulator/Devices/1/data/Containers/Bundle/Application/2"
        for name, path in (
            ("GashoCanary", f"{ours}/GashoCanary.app/GashoCanary"),
            ("GashoCanary", f"{RUNTIME}/Applications/GashoCanary.app/GashoCanary"),
            ("Other", f"{ours}/Other.app/Other"),
            ("com.apple.WebKit.WebContent", f"{RUNTIME}/Applications/x"),
            ("com.apple.WebKit.Networking", f"{RUNTIME}/Applications/x"),
        ):
            killed(self.folder, name=name, path=path)
            self.assertEqual(self.known(), [], path)
            (self.folder / f"{name}-1.ips").unlink()
        self.assertTrue(self.known())

    def test_the_reports_are_there_once_each_crash_has_its_own(self):
        reported = lambda: check_events.reported(self.folder, self.log)
        report(self.folder, "com.apple.WebKit.GPU-1.ips", LAYOUT_NULL, pid=8169)
        self.assertFalse(reported())
        report(self.folder, "com.apple.WebKit.GPU-2.ips", UNKNOWN, pid=18262)
        self.assertTrue(reported(), "whatever they say")
        self.crashed(18262, 18300)
        self.assertFalse(reported())


def events(folder, *left_out, more=()):
    """An events.jsonl of an app that found its settings, started its wasm module and drew its first screen, without the
    events named in `left_out` and with `more` at its end."""
    lines = [
        {"event": "launched", "at": 100},
        {"event": "host-start", "at": 900, "config": "saved"},
        {"event": "page-loaded", "at": 950},
        {"event": "host-running", "at": 2000},
        {"event": "host-ready", "at": 2500},
    ]
    lines = [line for line in lines if line["event"] not in left_out] + list(more)
    path = folder / "events.jsonl"
    path.write_text("\n".join(json.dumps(line) for line in lines))
    return path


FAILED = {"event": "host-failed", "at": 3000}
# Runs 53118334058 and 53147305884: WebKit gave up its GPU process after 15 s.
NO_PROGRAM = {
    **FAILED,
    "place": "wgpu-hal-31.0.1/src/gles/device.rs:833:54",
    "reason": "called Result::unwrap on an Err value Unable to create program object",
}


class Clock:
    """Time that passes only when slept, and does `then` once it is `at`."""

    def __init__(self, at=0, then=lambda: None):
        self.now, self.at, self.then = 0, at, then

    def monotonic(self):
        return self.now

    def sleep(self, seconds):
        before, self.now = self.now, self.now + seconds
        if before < self.at <= self.now:
            self.then()


class Check(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.folder = pathlib.Path(self.temporary.name)
        self.crashes = self.folder / "crash-reports"
        self.crashes.mkdir()

    def tearDown(self):
        self.temporary.cleanup()

    def check(self, path, log=None):
        self.out = io.StringIO()
        with contextlib.redirect_stdout(self.out), contextlib.redirect_stderr(io.StringIO()):
            return check_events.check(path, log, self.crashes)

    def test_an_app_that_drew_its_first_screen_passes(self):
        self.assertEqual(self.check(events(self.folder)), 0)
        self.assertIn("2500 ms", self.out.getvalue())

    def test_nothing_drawn_with_the_metal_bug_passes(self):
        report(self.crashes, "SimMetalHost-1.ips", DELETE_NULL)
        self.assertEqual(self.check(events(self.folder, "host-ready")), 0)
        self.assertEqual(self.check(events(self.folder, "host-ready", more=[FAILED])), 0)
        self.assertEqual(self.check(events(self.folder, more=[FAILED])), 0)

    def test_nothing_drawn_without_the_metal_bug_fails(self):
        self.assertEqual(self.check(events(self.folder, "host-ready")), 1)
        self.assertEqual(self.check(events(self.folder, more=[FAILED])), 1)

    def test_a_crash_of_webkits_gpu_process_fails_without_the_metal_bug(self):
        log = self.folder / "simulator.log"
        log.write_text("WebKit: gpuProcessExited: reason=Crash\n")
        self.assertEqual(self.check(events(self.folder), log), 1)
        report(self.crashes, "SimMetalHost-1.ips", DELETE_NULL)
        self.assertEqual(self.check(events(self.folder), log), 0)

    def test_a_crash_of_webkits_gpu_process_on_intel_passes_only_with_its_own_report(self):
        log = self.folder / "simulator.log"
        log.write_text(
            "GPUProcessProxy::gpuProcessExited: reason=Crash\n"
            "WebProcessPool::gpuProcessDidExit: PID=18262, reason=Crash\n"
        )
        report(self.crashes, "com.apple.WebKit.GPU-1.ips", LAYOUT_NULL, pid=8169)
        self.assertEqual(self.check(events(self.folder), log), 1)
        report(self.crashes, "com.apple.WebKit.GPU-2.ips", LAYOUT_NULL, pid=18262)
        self.assertEqual(self.check(events(self.folder), log), 0)
        self.assertEqual(self.check(events(self.folder, "host-running"), log), 1)

    def late(self, clock, timeout=900):
        """Waits for the report of the GPU process that crashed, 18262, and checks."""
        log = self.folder / "simulator.log"
        log.write_text(
            "GPUProcessProxy::gpuProcessExited: reason=Crash\n"
            "WebProcessPool::gpuProcessDidExit: PID=18262, reason=Crash\n"
        )
        with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
            waited = check_events.wait_reported(self.crashes, log, timeout, clock)
        return waited, self.check(events(self.folder), log)

    def test_a_report_written_later_than_ten_minutes_passes(self):
        clock = Clock(700, lambda: report(self.crashes, "com.apple.WebKit.GPU-1.ips", LAYOUT_NULL, pid=18262))
        self.assertEqual(self.late(clock), (0, 0))
        self.assertLess(clock.now, 720, "no longer than it takes")

    def test_a_late_report_of_another_crash_fails(self):
        clock = Clock(700, lambda: report(self.crashes, "com.apple.WebKit.GPU-1.ips", UNKNOWN, pid=18262))
        self.assertEqual(self.late(clock), (0, 1))

    def test_a_report_that_never_comes_fails(self):
        clock = Clock(700, lambda: report(self.crashes, "com.apple.WebKit.GPU-1.ips", LAYOUT_NULL, pid=8169))
        self.assertEqual(self.late(clock), (1, 1))
        self.assertGreaterEqual(clock.now, 900)

    def test_an_app_that_stopped_while_no_process_crashed_fails_whatever_it_says(self):
        log = self.folder / "simulator.log"
        log.write_text("WebProcessPool::gpuProcessDidExit: PID=0, reason=Unresponsive\n")
        for crash in (None, lambda: killed(self.crashes), lambda: report(self.crashes, "Spotlight-1.ips", SLICE_ASSERT)):
            if crash:
                crash()
            for stop in (FAILED, NO_PROGRAM, {**FAILED, "reason": "index out of bounds"}):
                self.assertEqual(self.check(events(self.folder, "host-ready", more=[stop]), log), 1, stop)

    def test_the_summary_says_why_the_app_stopped(self):
        self.check(events(self.folder, "host-ready", more=[NO_PROGRAM]))
        self.assertIn(NO_PROGRAM["place"], self.out.getvalue())
        self.assertIn(NO_PROGRAM["reason"], self.out.getvalue())

    def wait_ready(self, path, log, clock):
        with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
            return check_events.wait(path, "host-ready", 180, optional=True, crash_since=self.folder, log=log, clock=clock)

    def test_the_first_screen_is_not_waited_for_once_the_gpu_process_crashed(self):
        log = self.folder / "simulator.log"
        log.write_text("")
        path = events(self.folder, "host-ready")
        clock = Clock(5, lambda: log.write_text("WebProcessPool::gpuProcessDidExit: PID=18262, reason=Crash\n"))
        self.assertEqual(self.wait_ready(path, log, clock), 1)
        self.assertLess(clock.now, 10)
        # A slow Mac is waited for.
        log.write_text("")
        clock = Clock(100, lambda: events(self.folder))
        self.assertEqual(self.wait_ready(path, log, clock), 0)

    def test_a_wasm_module_that_did_not_start_fails_even_with_the_metal_bug(self):
        report(self.crashes, "SimMetalHost-1.ips", DELETE_NULL)
        self.assertEqual(self.check(events(self.folder, "host-running")), 1)

    def test_a_page_that_did_not_load_or_whose_process_ended_fails_even_with_the_metal_bug(self):
        report(self.crashes, "SimMetalHost-1.ips", DELETE_NULL)
        for name in ("navigation-failed", "web-process-terminated"):
            self.assertEqual(self.check(events(self.folder, more=[{"event": name}])), 1, name)

    def test_settings_that_did_not_last_fail_even_with_the_metal_bug(self):
        report(self.crashes, "SimMetalHost-1.ips", DELETE_NULL)
        path = events(self.folder)
        path.write_text(path.read_text().replace('"config": "saved"', '"config": "none"'))
        self.assertEqual(self.check(path), 1)
        self.assertEqual(self.check(events(self.folder, "host-start")), 1)

    def secrets(self, *paths):
        with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
            return check_events.secrets(paths)

    def test_a_token_in_a_log_fails(self):
        clean, dirty = self.folder / "clean.log", self.folder / "dirty.log"
        clean.write_text("GASHO_EVENT {}\n")
        dirty.write_text("line\nCookie: gasho_device=gasho-secret-1\n")
        self.assertEqual(self.secrets(clean), 0)
        self.assertEqual(self.secrets(clean, dirty), 1)

    def test_a_log_that_is_not_there_fails(self):
        self.assertEqual(self.secrets(self.folder / "none.log"), 1)

    def test_a_token_in_a_folder_of_logs_fails_also_in_a_compressed_one(self):
        folder = self.folder / "logs"
        folder.mkdir()
        self.assertEqual(self.secrets(folder), 1, "a folder without a log")
        (folder / "20270102-000.jsonl").write_text("{}\n")
        (folder / "20270101-000.jsonl.gz").write_bytes(gzip.compress(b"{}\n"))
        self.assertEqual(self.secrets(folder), 0)
        (folder / "20270101-001.jsonl.gz").write_bytes(gzip.compress(b"{}\ntoken=gasho-secret-1\n"))
        self.assertEqual(self.secrets(folder), 1)

    def test_a_compressed_log_that_cannot_be_read_fails(self):
        path = self.folder / "20270101-000.jsonl.gz"
        path.write_bytes(gzip.compress(b"line\n" * 100)[:-9])
        self.assertEqual(self.secrets(path), 1)

    def documents(self, *names):
        folder = self.folder / f"Documents-{len(names)}"
        folder.mkdir()
        for name in names:
            (folder / name).write_text("")
        with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
            return check_events.documents(folder)

    def test_only_the_event_log_may_be_in_documents(self):
        self.assertEqual(self.documents("events.jsonl"), 0)
        self.assertEqual(self.documents("events.jsonl", ".config"), 1)
        self.assertEqual(self.documents(), 1)


if __name__ == "__main__":
    unittest.main()
