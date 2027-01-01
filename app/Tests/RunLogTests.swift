// SPDX-FileCopyrightText: 2027 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

import XCTest
import zlib

@testable import GashoCanary

/// The run log's files (RunLog): 4rtofl/Gasho.iOS#46. That a line of the page comes to it: HostPageTests.
final class RunLogTests: XCTestCase {
    private final class Clock: @unchecked Sendable {
        var now: Date

        init(_ text: String) {
            now = Self.date(text)
        }

        func set(_ text: String) {
            now = Self.date(text)
        }

        private static func date(_ text: String) -> Date {
            let form = ISO8601DateFormatter()
            form.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return form.date(from: text)!
        }
    }

    private var directory = URL(fileURLWithPath: "/")
    private let clock = Clock("2027-01-02T03:04:05.678Z")

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathComponent("logs")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory.deletingLastPathComponent())
    }

    /// As the app opens it when it starts.
    private func open(_ limits: RunLog.Limits = RunLog.Limits()) -> RunLog {
        RunLog(directory: directory, now: { [clock] in clock.now }, limits: limits)
    }

    private func names() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
    }

    private func text(_ name: String) throws -> String {
        try String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8)
    }

    /// Puts a file there as an earlier start left it.
    private func put(_ name: String, _ data: Data) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: directory.appendingPathComponent(name))
    }

    private func put(_ name: String, _ text: String) throws {
        try put(name, Data(text.utf8))
    }

    private func unpacked(_ name: String) throws -> String {
        let file = try XCTUnwrap(gzopen(directory.appendingPathComponent(name).path, "rb"))
        defer { gzclose(file) }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let count = gzread(file, &buffer, UInt32(buffer.count))
            XCTAssertGreaterThanOrEqual(count, 0, name)
            guard count > 0 else {
                break
            }
            data.append(contentsOf: buffer[0..<Int(count)])
        }
        return String(decoding: data, as: UTF8.self)
    }

    // The form of a line, which all of Gasho's logs share

    func testALineHasItsTimeItsLevelAndWhoWroteItInThisOrder() throws {
        let log = open()
        log.write(.warn, from: "hub", "切れた \"理由\"\\\n\u{1}")
        XCTAssertEqual(try text("20270102-000.jsonl"),
                       #"{"at":"2027-01-02T03:04:05.678Z","level":"warn","from":"hub","text":"切れた \"理由\"\\\n\u0001"}"# + "\n")
    }

    func testALongTextIsCutBetweenCharactersAndDebugIsNotWritten() throws {
        let log = open()
        log.write(.debug, from: "gpui", "not written")
        log.write(.info, from: "gpui", String(repeating: "あ", count: 3000))
        let lines = try text("20270102-000.jsonl").split(separator: "\n")
        XCTAssertEqual(lines.count, 1)
        // 8192 bytes hold 2730 of 3 bytes.
        XCTAssertTrue(lines[0].hasSuffix(String(repeating: "あ", count: 2730) + "…(+810 bytes)\"}"))
        XCTAssertEqual(lines[0].filter { $0 == "あ" }.count, 2730)
    }

    // 1

    func testTheLinesOfTheStartBeforeAreThereAfterTheNext() throws {
        var log: RunLog? = open()
        log?.write(.info, from: "start", "first")
        log = nil
        clock.set("2027-01-02T04:00:00.000Z")
        log = open()
        log?.write(.info, from: "start", "second")
        log?.settle()
        XCTAssertEqual(try names(), ["20270102-000.jsonl"])
        let lines = try text("20270102-000.jsonl").split(separator: "\n")
        XCTAssertEqual(lines.count, 2)
        XCTAssertTrue(lines[0].contains("first") && lines[1].contains("second"))
    }

    func testALineThatWasCutShortIsNotJoinedByTheNext() throws {
        try put("20270102-000.jsonl", #"{"at":"2027"#)
        open().write(.info, from: "start", "whole")
        let lines = try text("20270102-000.jsonl").split(separator: "\n")
        XCTAssertEqual(lines.count, 2)
        XCTAssertNoThrow(try JSONSerialization.jsonObject(with: Data(lines[1].utf8)))
    }

    // 2

    func testTheFileOfTheDayBeforeIsCompressedWithAllItsLines() throws {
        let log = open()
        clock.set("2027-01-02T23:59:59.999Z")
        for number in 0..<500 {
            log.write(.info, from: "test", "line \(number)")
        }
        let before = try text("20270102-000.jsonl")
        XCTAssertEqual(before.split(separator: "\n").count, 500)

        clock.set("2027-01-03T00:00:00.000Z")
        log.write(.info, from: "test", "the next day")
        log.settle()
        XCTAssertEqual(try names(), ["20270102-000.jsonl.gz", "20270103-000.jsonl"])
        XCTAssertEqual(try unpacked("20270102-000.jsonl.gz"), before)
        XCTAssertEqual(try text("20270103-000.jsonl").split(separator: "\n").count, 1)
    }

    func testAFileIsFullAtItsLimitAndTheClockGoingBackMakesNoOther() throws {
        let log = open(RunLog.Limits(segmentBytes: 200))
        for number in 0..<6 {
            log.write(.info, from: "test", "line \(number)")
        }
        log.settle()
        // Of 79 bytes each: 3 reach 200.
        XCTAssertEqual(try names(), ["20270102-000.jsonl.gz", "20270102-001.jsonl"])
        clock.set("2027-01-01T00:00:00.000Z")
        log.write(.info, from: "test", "line 6")
        log.settle()
        XCTAssertEqual(try names(), ["20270102-000.jsonl.gz", "20270102-001.jsonl.gz", "20270102-002.jsonl"])
        XCTAssertTrue(try text("20270102-002.jsonl").contains("2027-01-01T00:00:00.000Z"))
    }

    func testWhatASweepThatEndedOnTheWayLeftIsPutRight() throws {
        try put("20270101-000.jsonl", "of the day before\n")
        try put("20270101-000.jsonl.gz.0123456789abcdef.tmp", "half")
        // Compressed, but the file it was made from was not removed yet.
        try put("20270101-001.jsonl", "whole\n")
        try put("20270101-001.jsonl.gz", "half")
        try put("20270101-002.jsonl.gz.0123456789abcdef.tmp", "half")
        try put("notes.jsonl", "not the log's")
        open().settle()
        XCTAssertEqual(try names(), ["20270101-000.jsonl.gz", "20270101-001.jsonl.gz", "20270102-000.jsonl", "notes.jsonl"])
        XCTAssertEqual(try unpacked("20270101-000.jsonl.gz"), "of the day before\n")
        XCTAssertEqual(try unpacked("20270101-001.jsonl.gz"), "whole\n")
    }

    // 3

    func testFilesOfMoreThan30DaysAgoAreRemoved() throws {
        for name in ["20261202-000.jsonl", "20261202-001.jsonl.gz", "20261203-000.jsonl.gz", "20270101-000.jsonl.gz"] {
            try put(name, "x\n")
        }
        open().settle()
        XCTAssertEqual(try names(), ["20261203-000.jsonl.gz", "20270101-000.jsonl.gz", "20270102-000.jsonl"])
    }

    func testTheOldestAreRemovedPastTheTotalAndTheOneBeingWrittenStays() throws {
        // By the number, not by the letters of the name.
        for number in ["998", "999", "1000", "1001", "1002"] {
            try put("20270101-\(number).jsonl.gz", Data(count: 100))
        }
        open(RunLog.Limits(totalBytes: 250)).settle()
        XCTAssertEqual(try names(), ["20270101-1001.jsonl.gz", "20270101-1002.jsonl.gz", "20270102-000.jsonl"])

        let log = open(RunLog.Limits(totalBytes: 0))
        log.write(.info, from: "test", "stays")
        log.settle()
        XCTAssertEqual(try names(), ["20270102-000.jsonl"])
        XCTAssertTrue(try text("20270102-000.jsonl").contains("stays"))
    }

    // 4

    func testTheAppGoesOnWhileNothingCanBeWrittenAndTheLostLinesAreCounted() throws {
        // A file where the folder is to be.
        let parent = directory.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        try Data().write(to: directory)
        let log = open()
        log.write(.error, from: "test", "lost")
        try FileManager.default.removeItem(at: directory)
        // Not tried again before 30 s have gone by.
        clock.set("2027-01-02T03:04:35.000Z")
        log.write(.error, from: "test", "lost too")
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))

        clock.set("2027-01-02T03:04:36.000Z")
        log.write(.info, from: "test", "written")
        let lines = try text("20270102-000.jsonl").split(separator: "\n")
        XCTAssertEqual(lines.count, 2)
        XCTAssertTrue(lines[0].contains(#""level":"warn""#) && lines[0].contains("2 lines were not written ("), "\(lines[0])")
        XCTAssertTrue(lines[1].contains("written"))
    }

    func testALineWrittenInPartOnAFullDiskDoesNotSpoilTheNext() throws {
        final class Disk: @unchecked Sendable {
            var room = Int.max
        }
        let disk = Disk()
        let log = RunLog(directory: directory, now: { [clock] in clock.now }) { file, bytes, count in
            guard disk.room > 0 else {
                errno = ENOSPC
                return -1
            }
            let written = Darwin.write(file, bytes, min(count, disk.room))
            disk.room -= written
            return written
        }
        log.write(.info, from: "test", "one")
        disk.room = 10
        log.write(.info, from: "test", "two")
        disk.room = Int.max
        clock.set("2027-01-02T03:05:00.000Z")
        log.write(.info, from: "test", "three")
        let lines = try text("20270102-000.jsonl").split(separator: "\n")
        XCTAssertEqual(lines.count, 4)
        XCTAssertEqual(lines[1].utf8.count, 10)
        XCTAssertTrue(lines[2].contains("1 lines were not written (No space left on device)"), "\(lines[2])")
        XCTAssertTrue(lines[3].contains("three"))
    }

    // 5

    func testATokenIsInNoFile() throws {
        let log = open()
        let shaped = "Q29udHJvbC1QbGFuZS1Ub2tlbl8xMjM0NTY3ODkwYWI"
        log.redactor.add("told to be secret")
        log.write(.error, from: "hub", "GET ws://u:pw-one@hub/ws?token=pw-two: \(shaped), password=pw-three, told to be secret")
        let all = try text("20270102-000.jsonl")
        XCTAssertTrue(all.contains("GET ws://…@hub/ws?…"), all)
        for secret in ["pw-one", "pw-two", "pw-three", shaped, "told to be secret"] {
            XCTAssertFalse(all.contains(secret), secret)
        }
    }

    /// In the app's own log, which ci/sim-test.sh looks through for the token too.
    func testATokenIsNotInTheAppsOwnLog() throws {
        RunLog.shared.write(.error, from: "tests", "sent cookie: \(Server.cookie)")
        let last = try XCTUnwrap(runLogLines(RunLog.shared).last { $0["from"] == "tests" })
        XCTAssertEqual(last["text"], "sent cookie: …")
    }

    // 7

    /// That Documents has nothing but the event log: ci/check-events.py --documents, after these tests.
    func testTheAppsLogIsOutOfDocumentsAndOfTheBackup() throws {
        let directory = RunLog.shared.directory
        XCTAssertTrue(directory.path.hasSuffix("/Library/Application Support/logs"), directory.path)
        let values = try URL(fileURLWithPath: directory.path).resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(values.isExcludedFromBackup, true)
        let mode = try FileManager.default.attributesOfItem(atPath: directory.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o700)
        // The app wrote that it started.
        XCTAssertTrue(try runLogLines(RunLog.shared).contains { $0["from"] == "shell" && $0["level"] == "info" })
    }
}
