# SPDX-FileCopyrightText: 2026 4rtofl
#
# SPDX-License-Identifier: MPL-2.0

"""Tests of ci/check-events.py: its telling of the simulator's Metal bug from other crashes (simulator_metal_bug), and
what its check fails on when the screen is not drawn or the settings do not last (check), and its look for tokens in the
logs (secrets).

  python3 -B -I ci/test_check_events.py
"""

import contextlib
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


def report(folder, name, frames, exception="EXC_BAD_ACCESS"):
    """Writes a crash report (.ips: a JSON header line, then a JSON body) whose faulting thread has these frames."""
    images = sorted({image for image, _ in frames})
    body = {
        "exception": {"type": exception},
        "faultingThread": 0,
        "threads": [{"frames": [{"imageIndex": images.index(image), "symbol": symbol} for image, symbol in frames]}],
        "usedImages": [{"name": image} for image in images],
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
UNKNOWN = [
    ("WebCore", "WebCore::GraphicsContextGL::drawArrays"),
    ("libANGLE-shared.dylib", "rx::ContextMtl::drawArraysImpl"),
]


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
        report(self.folder, "GashoCanary-1.ips", [("GashoCanary", "Adapter.userContentController")], exception="EXC_CRASH")
        self.assertEqual(self.known(), [])

    def test_the_page_aborting_on_the_lost_connection_is_not(self):
        # The app and the page must not crash, even from the Metal host.
        report(self.folder, "SimMetalHost-1.ips", DELETE_NULL)
        report(self.folder, "com.apple.WebKit.WebContent-1.ips", WEBKIT_XPC, exception="EXC_CRASH")
        self.assertEqual(self.known(), [])


def events(folder, *names):
    """An events.jsonl with the page started, its early report (7 parts, the Keychain round trip) and more events."""
    lines = [
        {"event": "launched"},
        {"event": "main", "main": {"sinceLaunchMs": 1000, "sinceNavigationMs": 500}},
        {"event": "host-save", "saved": True},
        {
            "event": "report",
            "early": True,
            "plugin": {"returned": 7, "modeled": 7, "error": None},
            "keychain": {"matched": True, "earlierLaunches": 1, "error": None},
        },
    ]
    extra = {
        # Run 50638299787: wgpu could not make its programs once the context was lost, before GPUI's first frame.
        "page-error": {
            "event": "page-error",
            "pageError": "Unreachable code should not be executed",
            "diagnostics": {"when": "error", "canvas": {"backing": [1, 1], "contextLost": True}},
        },
        "context-lost": {"event": "diagnostics", "diagnostics": {"when": "context-lost", "canvas": {}}},
        "unknown-page-error": {"event": "page-error", "pageError": "panicked at egpui", "diagnostics": {"canvas": {}}},
    }
    lines += [extra[name] for name in names]
    path = folder / "events.jsonl"
    path.write_text("\n".join(json.dumps(line) for line in lines))
    return path


class Check(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.folder = pathlib.Path(self.temporary.name)
        self.crashes = self.folder / "crash-reports"
        self.crashes.mkdir()

    def tearDown(self):
        self.temporary.cleanup()

    def check(self, path):
        with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
            return check_events.check(path, [], None, self.crashes)

    def test_nothing_drawn_with_the_metal_bug_passes(self):
        report(self.crashes, "SimMetalHost-1.ips", DELETE_NULL)
        self.assertEqual(self.check(events(self.folder, "context-lost", "page-error")), 0)

    def test_nothing_drawn_without_the_metal_bug_fails(self):
        self.assertEqual(self.check(events(self.folder, "context-lost", "page-error")), 1)

    def test_a_panic_without_a_lost_context_fails_even_with_the_metal_bug(self):
        report(self.crashes, "SimMetalHost-1.ips", DELETE_NULL)
        self.assertEqual(self.check(events(self.folder, "unknown-page-error")), 1)

    def test_no_main_fails_even_with_the_metal_bug(self):
        report(self.crashes, "SimMetalHost-1.ips", DELETE_NULL)
        path = events(self.folder)
        path.write_text("\n".join(line for line in path.read_text().splitlines() if '"main"' not in line))
        self.assertEqual(self.check(path), 1)

    def test_a_wrong_count_in_the_model_fails_even_with_the_metal_bug(self):
        report(self.crashes, "SimMetalHost-1.ips", DELETE_NULL)
        path = events(self.folder)
        path.write_text(path.read_text().replace('"modeled": 7', '"modeled": 6'))
        self.assertEqual(self.check(path), 1)

    def test_settings_that_do_not_come_back_or_did_not_last_fail(self):
        report(self.crashes, "SimMetalHost-1.ips", DELETE_NULL)
        for wrong in (('"matched": true', '"matched": false'), ('"earlierLaunches": 1', '"earlierLaunches": 0'),
                      ('"saved": true', '"saved": false')):
            path = events(self.folder)
            path.write_text(path.read_text().replace(*wrong))
            self.assertEqual(self.check(path), 1, wrong)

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


if __name__ == "__main__":
    unittest.main()
