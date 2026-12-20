// SPDX-FileCopyrightText: 2026 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

import Darwin
import Foundation

/// When the app's process started, from the kernel, so the time to the first frame counts the launch itself.
enum Launch {
    static let processStartMs: Double = {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0 else {
            return Date().timeIntervalSince1970 * 1000
        }
        let start = info.kp_proc.p_un.__p_starttime
        return Double(start.tv_sec) * 1000 + Double(start.tv_usec) / 1000
    }()

    static func sinceProcessStartMs() -> Double {
        (Date().timeIntervalSince1970 * 1000 - processStartMs).rounded()
    }
}

/// The app's own memory. The page runs in WebKit's process, whose memory the app cannot read; the page shows its
/// wasm memory itself.
enum Memory {
    /// `phys_footprint`: what Xcode's memory gauge shows and what jetsam limits.
    static func footprintText() -> String {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else {
            return "?"
        }
        let megabytes = { (bytes: UInt64) in String(format: "%.1f MB", Double(bytes) / 1_048_576) }
        return "footprint \(megabytes(info.phys_footprint))・peak RSS \(megabytes(UInt64(info.resident_size_peak)))"
    }
}
