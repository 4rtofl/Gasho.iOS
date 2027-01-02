// SPDX-FileCopyrightText: 2027 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

import Darwin
import Foundation
import zlib

/// What the app and the shell did, kept over the launches: one JSON object a line, in Library/Application Support/logs,
/// which neither the Files app shows nor a backup has. What the app says comes through `gashoHost.log` (web/host.mjs).
///
/// The files are as those of Gasho.Daemon's gasho-log, which the other parts of Gasho write with:
///
/// - `{"at":"2027-01-02T03:04:05.678Z","level":"info","from":"hub","text":"…"}`, without secrets (Redactor), in one write.
/// - `<YYYYMMDD>-<number>.jsonl`, by the day in UTC. The next one is begun on the next day, and when one is full.
/// - One that is done is compressed to `.jsonl.gz`, by way of a `.tmp`, and the old ones are removed: at the
///   launch and as the next one is begun, on a queue of its own (`sweep`).
///
/// Nothing here fails the app: while no file can be written, the lines are dropped and counted, and it is tried again
/// every 30 s. There is one process, so no file is locked, as gasho-log's are.
///
/// Not the event log (EventLog), which CI reads and which starts empty at each launch.
final class RunLog: @unchecked Sendable {
    enum Level: String {
        case error, warn, info
        /// Not written.
        case debug
    }

    /// How much is kept.
    struct Limits {
        /// A file of this size is full.
        var segmentBytes = 10 << 20
        /// A file of a day before this many days ago is removed.
        var keepDays = 30
        /// Past this in all, the oldest compressed files are removed.
        var totalBytes = 50 << 20
        /// A longer text is cut.
        var lineBytes = 8 << 10
    }

    /// As write(2).
    typealias Output = @Sendable (_ file: Int32, _ bytes: UnsafeRawPointer, _ count: Int) -> Int

    static let shared = RunLog(
        directory: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("logs", isDirectory: true)
    )

    /// How long it waits before it opens a file again, after one could not be opened or written.
    private static let againMs: Int64 = 30_000
    /// How long `from` may be.
    private static let fromBytes = 128

    let directory: URL
    let redactor = Redactor()
    private let now: @Sendable () -> Date
    private let limits: Limits
    private let output: Output
    private let sweeper = DispatchQueue(label: "org.Artofl.gasho.canary.runlog", qos: .utility)

    /// For all below, and for which files there are: held while one is numbered, and while a compressed one takes the
    /// place of what it was made from.
    private let lock = NSLock()
    private var current: OpenFile?
    private var failedAt: Int64?
    /// The lines not written since the last that was, and why.
    private var lost = 0
    private var why = ""

    /// `now` and `output` are the system's, but in tests.
    init(
        directory: URL,
        now: @escaping @Sendable () -> Date = { Date() },
        limits: Limits = Limits(),
        output: @escaping Output = { Darwin.write($0, $1, $2) }
    ) {
        self.directory = directory
        self.now = now
        self.limits = limits
        self.output = output
        lock.withLock {
            _ = try? ready(Self.milliseconds(now()))
        }
        sweepSoon()
    }

    /// Writes a line, without its secrets. `from` is the part of the program that says it.
    func write(_ level: Level, from: String, _ text: String) {
        guard level != .debug else {
            return
        }
        let from = Self.cut(redactor.redact(from), Self.fromBytes)
        let text = Self.cut(redactor.redact(text), limits.lineBytes)
        let switched = lock.withLock { () -> Bool in
            let now = Self.milliseconds(self.now())
            var switched = false
            do {
                switched = try ready(now)
                if lost > 0 {
                    try append(Self.line(now, .warn, from: "run-log", "\(lost) lines were not written (\(why))"), now)
                    lost = 0
                }
                try append(Self.line(now, level, from: from, text), now)
            } catch {
                lost += 1
                why = Self.reason(error)
            }
            return switched
        }
        if switched {
            sweepSoon()
        }
    }

    /// Waits until the files that are done are compressed, and the old ones removed.
    func settle() {
        sweeper.sync {}
    }

    // MARK: The file being written. With `lock` held.

    private final class OpenFile {
        let key: Key
        let file: Int32
        var size: Int
        /// Whether it ends within a line.
        var torn: Bool

        init(key: Key, file: Int32) throws {
            self.key = key
            self.file = file
            var info = stat()
            guard fstat(file, &info) == 0 else {
                let failure = Failure()
                close(file)
                throw failure
            }
            size = Int(info.st_size)
            var last = UInt8(ascii: "\n")
            if size > 0 {
                pread(file, &last, 1, info.st_size - 1)
            }
            torn = last != UInt8(ascii: "\n")
        }

        deinit {
            close(file)
        }
    }

    /// Makes sure that there is a file to write a line of `now` to. Gives whether it is another than before.
    private func ready(_ now: Int64) throws -> Bool {
        if let failedAt {
            // Also when the clock went back.
            guard !(failedAt..<failedAt + Self.againMs).contains(now) else {
                throw Lasting(why: why)
            }
        }
        if let current, Self.day(now) <= current.key.day, current.size < limits.segmentBytes {
            return false
        }
        current = nil
        do {
            current = try openFile(now)
            failedAt = nil
            return true
        } catch {
            failedAt = now
            why = Self.reason(error)
            throw error
        }
    }

    /// Goes on with the newest file, if it is of today, not compressed and not full; else makes the next.
    private func openFile(_ now: Int64) throws -> OpenFile {
        try makeDirectory()
        let segments = try list()
        // None is dated before another that is there, whatever the clock says: they are read in this order.
        let last = segments.last
        let day = max(last?.key.day ?? 0, Self.day(now))
        var number = 0
        if let last, last.key.day == day {
            if let size = last.plain, last.gz == nil, size < limits.segmentBytes {
                let file = Darwin.open(path(last.key, .plain), O_RDWR | O_APPEND | O_CLOEXEC)
                if file >= 0 {
                    return try OpenFile(key: last.key, file: file)
                }
            }
            number = last.key.number + 1
        }
        // A number is free, unless something else than a file has its name.
        for free in number..<number + 1000 {
            let key = Key(day: day, number: free)
            let file = Darwin.open(path(key, .plain), O_RDWR | O_APPEND | O_CLOEXEC | O_CREAT | O_EXCL, 0o600)
            if file >= 0 {
                return try OpenFile(key: key, file: file)
            }
            if errno != EEXIST {
                throw Failure()
            }
        }
        throw Failure(code: EEXIST)
    }

    private func makeDirectory() throws {
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        chmod(directory.path, 0o700)
        var directory = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? directory.setResourceValues(values)
    }

    /// Writes a line at the end, in one write, if the system takes it whole. When it fails, the file is opened again
    /// later, and seen to end within a line then.
    private func append(_ line: String, _ now: Int64) throws {
        guard let current else {
            throw Failure(code: ENOENT)
        }
        let bytes = Array(((current.torn ? "\n" : "") + line + "\n").utf8)
        var written = 0
        while written < bytes.count {
            let count = bytes.withUnsafeBytes { output(current.file, $0.baseAddress! + written, bytes.count - written) }
            if count > 0 {
                written += count
            } else if count == 0 || errno != EINTR {
                let failure = Failure(code: count == 0 ? EIO : errno)
                self.current = nil
                failedAt = now
                throw failure
            }
        }
        current.torn = false
        current.size += bytes.count
    }

    // MARK: The files

    /// What a file's name says: its day (20270102) and its number on that day.
    private struct Key: Comparable {
        let day: Int
        let number: Int

        var name: String {
            String(format: "%08ld-%03ld", day, number)
        }

        static func < (one: Key, other: Key) -> Bool {
            (one.day, one.number) < (other.day, other.number)
        }

        init(day: Int, number: Int) {
            self.day = day
            self.number = number
        }

        /// nil for a name that is not written so, or has no such day.
        init?(_ text: Substring) {
            let parts = text.split(separator: "-", omittingEmptySubsequences: false)
            guard parts.count == 2, parts[0].utf8.count == 8, (3...15).contains(parts[1].utf8.count),
                  let day = Int(parts[0]), let number = Int(parts[1]), day >= 0, number >= 0
            else {
                return nil
            }
            self.init(day: day, number: number)
            guard name == text, RunLog.days(day) != nil else {
                return nil
            }
        }
    }

    private enum Kind: String {
        case plain = "jsonl"
        case gz = "jsonl.gz"
    }

    /// A file of the log, with the size of each form of it that is there.
    private struct Segment {
        let key: Key
        var plain: Int?
        var gz: Int?

        var size: Int {
            (plain ?? 0) + (gz ?? 0)
        }
    }

    private func path(_ key: Key, _ kind: Kind) -> String {
        directory.appendingPathComponent("\(key.name).\(kind.rawValue)").path
    }

    /// Where a file is compressed to, another each time: `<key>.jsonl.gz.0123456789abcdef.tmp`.
    private func newHalf(_ key: Key) -> String {
        path(key, .gz) + String(format: ".%016llx.tmp", UInt64.random(in: 0...UInt64.max))
    }

    /// What files were being compressed to when a sweep ended on the way.
    private func halves() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names
            .filter { name in
                let parts = name.split(separator: ".", omittingEmptySubsequences: false)
                return parts.count == 5 && Key(parts[0]) != nil && parts[1] == "jsonl" && parts[2] == "gz"
                    && parts[3].utf8.count == 16 && parts[3].allSatisfy { "0123456789abcdef".contains($0) }
                    && parts[4] == "tmp"
            }
            .map { directory.appendingPathComponent($0).path }
    }

    /// The files of the log, the oldest first. What else is in the folder is left out.
    private func list() throws -> [Segment] {
        var all: [String: Segment] = [:]
        for name in try FileManager.default.contentsOfDirectory(atPath: directory.path) {
            let parts = name.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, let kind = Kind(rawValue: String(parts[1])), let key = Key(parts[0]) else {
                continue
            }
            var info = stat()
            guard lstat(path(key, kind), &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
                continue
            }
            var segment = all[key.name] ?? Segment(key: key)
            switch kind {
            case .plain: segment.plain = Int(info.st_size)
            case .gz: segment.gz = Int(info.st_size)
            }
            all[key.name] = segment
        }
        return all.values.sorted { $0.key < $1.key }
    }

    // MARK: The sweep. On `sweeper`, one at a time.

    private func sweepSoon() {
        sweeper.async { self.sweep() }
    }

    /// Compresses the files that are done, and removes the old ones. What fails is tried again at the next one. What a
    /// sweep that ended on the way left is put right: while the lines are there as they were written, they are what
    /// counts.
    private func sweep() {
        let today = Self.days(Self.day(Self.milliseconds(now()))) ?? 0
        let expired = { (key: Key) in today - (Self.days(key.day) ?? today) > self.limits.keepDays }
        let (written, before) = lock.withLock { (current?.key, (try? list()) ?? []) }
        // Of a sweep that ended on the way: none but this one is at it now.
        halves().forEach { unlink($0) }
        for segment in before {
            let key = segment.key
            guard let size = segment.plain, key != written else {
                continue
            }
            if expired(key) {
                // Not compressed first: that would take room, which a full disk does not have.
                unlink(path(key, .gz))
                unlink(path(key, .plain))
            } else if size == 0 && segment.gz != nil {
                unlink(path(key, .plain))
            } else {
                compress(key)
            }
        }
        // Once more: the sizes are others now.
        let after = lock.withLock { (try? list()) ?? [] }
        var total = after.map(\.size).reduce(0, +)
        for segment in after where segment.plain == nil && segment.gz != nil {
            if expired(segment.key) || total > limits.totalBytes, unlink(path(segment.key, .gz)) == 0 {
                total -= segment.size
            }
        }
    }

    /// Writes `<key>.jsonl.gz`, whole or not at all, and removes `<key>.jsonl`.
    private func compress(_ key: Key) {
        let half = newHalf(key)
        guard let packed = pack(path(key, .plain), to: half) else {
            unlink(half)
            return
        }
        lock.withLock {
            // It may have been gone on with meanwhile, after one could not be written.
            var info = stat()
            guard current?.key != key, stat(path(key, .plain), &info) == 0, Int(info.st_size) == packed,
                  rename(half, path(key, .gz)) == 0
            else {
                unlink(half)
                return
            }
            unlink(path(key, .plain))
        }
    }

    /// Compresses a file to another, which is on the disk then, and as old as the first: who reads them goes by that.
    /// Gives how many bytes there were; nil when it failed.
    private func pack(_ from: String, to: String) -> Int? {
        let source = Darwin.open(from, O_RDONLY | O_CLOEXEC)
        guard source >= 0 else {
            return nil
        }
        defer { close(source) }
        let target = Darwin.open(to, O_WRONLY | O_CLOEXEC | O_CREAT | O_EXCL, 0o600)
        guard target >= 0 else {
            return nil
        }
        defer { close(target) }
        // `gzclose` closes the file it is given.
        let given = dup(target)
        guard given >= 0 else {
            return nil
        }
        guard let gz = gzdopen(given, "wb") else {
            close(given)
            return nil
        }
        var packed = 0
        var whole = false
        var buffer = [UInt8](repeating: 0, count: 64 << 10)
        while true {
            let count = read(source, &buffer, buffer.count)
            if count == 0 {
                whole = true
                break
            }
            if count < 0 && errno == EINTR {
                continue
            }
            guard count > 0, gzwrite(gz, buffer, UInt32(count)) == Int32(count) else {
                break
            }
            packed += count
        }
        var info = stat()
        guard gzclose(gz) == Z_OK, whole, fstat(source, &info) == 0 else {
            return nil
        }
        futimens(target, [info.st_atimespec, info.st_mtimespec])
        return fsync(target) == 0 ? packed : nil
    }

    // MARK: The line

    private static func line(_ now: Int64, _ level: Level, from: String, _ text: String) -> String {
        #"{"at":"\#(iso(now))","level":"\#(level.rawValue)","from":\#(quoted(from)),"text":\#(quoted(text))}"#
    }

    /// As JSON has it: the keys of an object of JSONSerialization have no order of their own, and a line's do.
    private static func quoted(_ text: String) -> String {
        var out = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{0}"..<" ": out += String(format: "\\u%04x", scalar.value)
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out + "\""
    }

    /// At most `limit` bytes of `text`, cut between two characters, with how many were left out.
    private static func cut(_ text: String, _ limit: Int) -> String {
        let bytes = Array(text.utf8)
        guard bytes.count > limit else {
            return text
        }
        var end = limit
        while end > 0, bytes[end] & 0xC0 == 0x80 {
            end -= 1
        }
        return "\(String(decoding: bytes[..<end], as: UTF8.self))…(+\(bytes.count - end) bytes)"
    }

    // MARK: Time, in ms since 1970, and days as the number a name has (20270102). All in UTC.

    private static func milliseconds(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded())
    }

    private static func calendar(_ now: Int64) -> tm {
        var seconds = time_t(now / 1000)
        var parts = tm()
        gmtime_r(&seconds, &parts)
        return parts
    }

    private static func day(_ now: Int64) -> Int {
        let parts = calendar(now)
        return (Int(parts.tm_year) + 1900) * 10000 + (Int(parts.tm_mon) + 1) * 100 + Int(parts.tm_mday)
    }

    /// 2027-01-02T03:04:05.678Z
    private static func iso(_ now: Int64) -> String {
        let parts = calendar(now)
        return String(format: "%04ld-%02ld-%02ldT%02ld:%02ld:%02ld.%03ldZ", Int(parts.tm_year) + 1900, Int(parts.tm_mon) + 1,
                      Int(parts.tm_mday), Int(parts.tm_hour), Int(parts.tm_min), Int(parts.tm_sec), Int(now % 1000))
    }

    /// How many days after 1970-01-01 a day is; nil when there is no such day.
    private static func days(_ day: Int) -> Int? {
        var parts = tm()
        parts.tm_year = Int32(day / 10000 - 1900)
        parts.tm_mon = Int32(day / 100 % 100 - 1)
        parts.tm_mday = Int32(day % 100)
        let seconds = Int64(timegm(&parts))
        // `timegm` takes the 30th of February for the 2nd of March.
        return Self.day(seconds * 1000) == day ? Int(seconds / 86400) : nil
    }

    // MARK: Failures

    private struct Failure: Error {
        var code = errno
    }

    /// The one of before, until it is tried again.
    private struct Lasting: Error {
        let why: String
    }

    private static func reason(_ error: Error) -> String {
        switch error {
        case let failure as Failure: String(cString: strerror(failure.code))
        case let lasting as Lasting: lasting.why
        default: error.localizedDescription
        }
    }
}
