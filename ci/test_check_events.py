# SPDX-FileCopyrightText: 2026 4rtofl
#
# SPDX-License-Identifier: MPL-2.0

"""Tests of ci/check-events.py's telling of the simulator's Metal bug from other crashes (simulator_metal_bug).

  python3 -B -I ci/test_check_events.py
"""

import importlib.util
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

    def test_other_processes_are_left_out(self):
        report(self.folder, "SimMetalHost-1.ips", DELETE_NULL)
        report(self.folder, "iconservicesagent-1.ips", WEBKIT_XPC, exception="EXC_CRASH")
        self.assertEqual(self.known(), ["SimMetalHost-1.ips"])


if __name__ == "__main__":
    unittest.main()
