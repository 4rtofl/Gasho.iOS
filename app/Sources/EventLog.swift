// SPDX-FileCopyrightText: 2026 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

import Foundation

/// What the shell saw, one JSON object a line, in Documents/events.jsonl (and on stdout, after `GASHO_EVENT `):
/// `{"event": <name>, "at": <ms since the process started>, ...fields}`. CI reads the file on the simulator
/// (ci/sim-smoke.sh, ci/check-events.py). It starts empty at each launch.
/// The Files app shows the folder while the app is on TestFlight alone, so nothing else goes there (app/project.yml). What is to be kept over the launches: RunLog.
final class EventLog: @unchecked Sendable {
    static let shared = EventLog()

    private let file: URL
    private let queue = DispatchQueue(label: "org.Artofl.gasho.canary.events")

    private init() {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        file = documents.appendingPathComponent("events.jsonl")
        try? Data().write(to: file)
    }

    func write(_ event: String, _ fields: [String: Any]) {
        var object = fields
        object["event"] = event
        object["at"] = Launch.sinceProcessStartMs()
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let line = String(data: data, encoding: .utf8)
        else {
            print("GASHO_EVENT {\"event\":\"unserializable\",\"name\":\"\(event)\"}")
            return
        }
        print("GASHO_EVENT \(line)")
        queue.sync {
            guard let handle = try? FileHandle(forWritingTo: file) else { return }
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data((line + "\n").utf8))
        }
    }
}
