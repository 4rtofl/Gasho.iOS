// SPDX-FileCopyrightText: 2026 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

import Darwin
import Foundation

/// When the app's process started, from the kernel, so that the times in the event log count the launch itself.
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
