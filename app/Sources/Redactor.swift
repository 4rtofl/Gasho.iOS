// SPDX-FileCopyrightText: 2027 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

import Foundation

/// Hides secrets in a line of the run log (RunLog):
///
/// - What was told to be secret (`add`), as it is and as a URL has it.
/// - URLs (http, https, ws, wss): the user and the password, and everything from "?" or "#" on.
/// - Values by their keys: `token: x`, `"password":"x"`, `Cookie: x`, and what follows Bearer and Basic.
/// - Words by their shape: the API keys' beginnings, a JWT, Gasho's registration code and its tokens.
///
/// The same as Gasho.Daemon's gasho-log (log/src/redact.rs), step by step: the examples both go by are in
/// app/Tests/Resources/redact.json, and a change of the rules starts there. So it is a plain walk over the text's bytes,
/// without regular expressions, and takes as long as the text is long: a line is hidden before it is cut.
///
/// It cannot tell a conversation from anything else: who logs must not pass one.
final class Redactor: @unchecked Sendable {
    private static let hidden = Array("…".utf8)
    private static let query = Array("?…".utf8)
    /// How often a text is gone over at most. Once is enough but where what was hidden has made a word of its rest.
    private static let passes = 8

    private let lock = NSLock()
    private var secrets = Secrets()

    /// From now on hides `value` wherever it is. One of less than 6 characters is not taken: it would be found in
    /// everything.
    func add(_ value: String) {
        guard value.unicodeScalars.count >= Secrets.shortest else {
            return
        }
        let bytes = Array(value.utf8)
        lock.withLock {
            secrets.add(bytes)
            secrets.add(percentEncoded(bytes))
        }
    }

    /// Hides the tokens in the app's settings (HostStore), wherever in the JSON they are.
    func addSecrets(ofSettings json: String) {
        func walk(_ value: Any) {
            if let all = value as? [Any] {
                all.forEach(walk)
            }
            for (key, value) in value as? [String: Any] ?? [:] {
                if let text = value as? String {
                    let key = key.lowercased()
                    if ["token", "secret", "password", "cookie"].contains(where: { key.hasSuffix($0) }) {
                        add(text)
                    }
                } else {
                    walk(value)
                }
            }
        }
        if let settings = try? JSONSerialization.jsonObject(with: Data(json.utf8)) {
            walk(settings)
        }
    }

    /// `text` without its secrets. Hiding them again changes nothing.
    func redact(_ text: String) -> String {
        let secrets = lock.withLock { self.secrets }
        var bytes = Array(text.utf8)
        for _ in 0..<Self.passes {
            guard let once = Self.hideOnce(bytes, secrets) else {
                break
            }
            bytes = once
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// The text with its secrets hidden; nil when that changes nothing. All, and each key, are looked for in the text as
    /// it is, and hidden at once, parts that overlap as one: so none keeps another from finding its own.
    private static func hideOnce(_ text: [UInt8], _ secrets: Secrets) -> [UInt8]? {
        var finder = Finder(text)
        finder.urls()
        // Before the others are among them.
        let queries = finder.parts.filter(\.isQuery)
        secrets.find(in: text) { finder.hide($0, $1) }
        finder.schemes()
        finder.keys(queries: queries)
        finder.shapes()
        guard !finder.parts.isEmpty else {
            return nil
        }
        // Of those that start at the same place, the one found first says what is put there.
        let parts = finder.parts.enumerated()
            .sorted { ($0.element.from, $0.offset) < ($1.element.from, $1.offset) }
            .map(\.element)
        var out: [UInt8] = []
        out.reserveCapacity(text.count)
        var copied = 0
        var next = 0
        while next < parts.count {
            let part = parts[next]
            var to = part.to
            next += 1
            while next < parts.count, parts[next].from < to {
                to = max(to, parts[next].to)
                next += 1
            }
            out += text[copied..<part.from]
            out += part.isQuery ? query : hidden
            copied = to
        }
        out += text[copied...]
        return out == text ? nil : out
    }
}

/// As a URL has it.
private func percentEncoded(_ value: [UInt8]) -> [UInt8] {
    let digits = Array("0123456789ABCDEF".utf8)
    return value.flatMap { byte -> [UInt8] in
        if isAlphanumeric(byte) || Array("-_.~".utf8).contains(byte) {
            return [byte]
        }
        return [UInt8(ascii: "%"), digits[Int(byte >> 4)], digits[Int(byte & 15)]]
    }
}

/// What was told to be secret.
private struct Secrets {
    static let shortest = 6

    /// By their first bytes, in lower case: a secret has as many at least. At each place of a text, only those that start
    /// as it does are compared with it.
    private var byStart: [UInt64: [[UInt8]]] = [:]
    /// Which bytes one of them starts with.
    private var first = [Bool](repeating: false, count: 256)

    private static func start(_ bytes: [UInt8], _ from: Int) -> UInt64 {
        var start: UInt64 = 0
        for index in from..<from + shortest {
            start = start << 8 | UInt64(lowercased(bytes[index]))
        }
        return start
    }

    mutating func add(_ value: [UInt8]) {
        guard value.count >= Self.shortest else {
            return
        }
        first[Int(value[0])] = true
        let start = Self.start(value, 0)
        if byStart[start]?.contains(value) != true {
            byStart[start, default: []].append(value)
        }
    }

    /// Whether `secret` is at `from`, the two digits after a "%" in any case: a URL may have them in either.
    private static func starts(_ text: [UInt8], _ from: Int, with secret: [UInt8]) -> Bool {
        guard text.count - from >= secret.count else {
            return false
        }
        var digits = 0
        for index in 0..<secret.count {
            let (theirs, ours) = (text[from + index], secret[index])
            if digits > 0 {
                digits -= 1
                if lowercased(theirs) != lowercased(ours) {
                    return false
                }
                continue
            }
            if theirs != ours {
                return false
            }
            if ours == UInt8(ascii: "%") {
                digits = 2
            }
        }
        return true
    }

    func find(in text: [UInt8], _ found: (_ from: Int, _ to: Int) -> Void) {
        guard !byStart.isEmpty, text.count >= Self.shortest else {
            return
        }
        for from in 0...text.count - Self.shortest where first[Int(text[from])] {
            let longest = byStart[Self.start(text, from)]?
                .filter { Self.starts(text, from, with: $0) }
                .map(\.count)
                .max()
            if let longest {
                found(from, from + longest)
            }
        }
    }
}

private func isUpper(_ byte: UInt8) -> Bool {
    (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte)
}

private func lowercased(_ byte: UInt8) -> UInt8 {
    isUpper(byte) ? byte + 0x20 : byte
}

private func isLower(_ byte: UInt8) -> Bool {
    (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte)
}

private func isDigit(_ byte: UInt8) -> Bool {
    (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
}

private func isAlphanumeric(_ byte: UInt8) -> Bool {
    isUpper(byte) || isLower(byte) || isDigit(byte)
}

private func isWord(_ byte: UInt8) -> Bool {
    isAlphanumeric(byte) || byte == UInt8(ascii: "_") || byte == UInt8(ascii: "-")
}

private enum Byte {
    static let lineFeed = UInt8(ascii: "\n")
    static let carriageReturn = UInt8(ascii: "\r")
    static let backslash = UInt8(ascii: "\\")
    static let slash = UInt8(ascii: "/")
    static let colon = UInt8(ascii: ":")
    static let equals = UInt8(ascii: "=")
    static let at = UInt8(ascii: "@")
}

/// Finds the parts of a text that are to be hidden. Every place is an index of a byte.
private struct Finder {
    struct Part {
        let from: Int
        let to: Int
        /// Whether "?…" is put in its place, rather than "…".
        let isQuery: Bool
    }

    private static let schemes = ["http", "https", "ws", "wss"].map { Array($0.utf8) }
    /// The ends of the keys whose value is the rest of the line.
    private static let lineKeys = ["authorization", "cookie"].map { Array($0.utf8) }
    /// The ends of the keys whose value is a word, or what is in quotes. The last is the cookie of a registered device.
    private static let wordKeys = ["token", "secret", "password", "passwd", "apikey", "api-key", "api_key", "gasho_device"]
        .map { Array($0.utf8) }
    private static let keyStarts = ["ghp_", "gho_", "ghu_", "ghs_", "ghr_", "github_pat_"].map { Array($0.utf8) }
    private static let urlEnds = Array("\"<>`".utf8)
    /// What may come between a port and the end of what a URL is in.
    private static let portEnds = Array(":,.;)]}'".utf8)
    private static let valueEnds = Array("&,;\"')".utf8)
    private static let separator = Array("://".utf8)

    private let text: [UInt8]
    private let count: Int
    private(set) var parts: [Part] = []

    init(_ text: [UInt8]) {
        self.text = text
        count = text.count
    }

    mutating func hide(_ from: Int, _ to: Int) {
        parts.append(Part(from: from, to: to, isQuery: false))
    }

    /// The first place from `from` on, before `end`, whose byte is as asked for.
    private func first(_ from: Int, _ end: Int, where found: (UInt8) -> Bool) -> Int? {
        var index = from
        while index < end {
            if found(text[index]) {
                return index
            }
            index += 1
        }
        return nil
    }

    /// The last "@" of `from..<end`.
    private func lastAt(_ from: Int, _ end: Int) -> Int? {
        var index = end
        while index > from {
            index -= 1
            if text[index] == Byte.at {
                return index
            }
        }
        return nil
    }

    /// The first place from `from` on with a blank character, a control character if `controls` says so, or one of
    /// `marks`; else the text's end.
    private func nextEnd(_ from: Int, marks: [UInt8], controls: Bool) -> Int {
        var index = from
        while index < count {
            let byte = text[index]
            if byte < 0x80 {
                let blank = byte == 0x20 || (0x09...0x0D).contains(byte)
                if blank || (controls && (byte < 0x20 || byte == 0x7F)) || marks.contains(byte) {
                    return index
                }
                index += 1
                continue
            }
            let length = byte < 0xE0 ? 2 : byte < 0xF0 ? 3 : 4
            guard index + length <= count else {
                return count
            }
            var value = UInt32(byte) & (length == 2 ? 0x1F : length == 3 ? 0x0F : 0x07)
            for next in text[index + 1..<index + length] {
                value = value << 6 | UInt32(next & 0x3F)
            }
            if let scalar = Unicode.Scalar(value),
               scalar.properties.isWhitespace || (controls && scalar.properties.generalCategory == .control) {
                return index
            }
            index += length
        }
        return count
    }

    /// Whether `from..<to` ends with `end`, which is in lower case, in any case.
    private func ends(_ from: Int, _ to: Int, with end: [UInt8]) -> Bool {
        guard to - from >= end.count else {
            return false
        }
        for index in 0..<end.count {
            if lowercased(text[to - end.count + index]) != end[index] {
                return false
            }
        }
        return true
    }

    private func starts(_ from: Int, _ to: Int, with start: [UInt8]) -> Bool {
        to - from >= start.count && text[from..<from + start.count].elementsEqual(start)
    }

    // MARK: URLs

    /// The first URL from `from` on: where its scheme starts, and where what follows its "://" does.
    private func nextURL(_ from: Int) -> (start: Int, at: Int)? {
        var index = from
        while let sign = first(index, count, where: { $0 == Byte.colon }) {
            guard starts(sign, count, with: Self.separator) else {
                index = sign + 1
                continue
            }
            if let longest = Self.schemes.filter({ ends(from, sign, with: $0) }).map(\.count).max() {
                return (sign - longest, sign + 3)
            }
            index = sign + 3
        }
        return nil
    }

    /// Hides the user of each URL, and its query with all that follows it up to what ends a URL: other URLs too, which
    /// may be of the query. Without a query, a URL ends where the next one starts.
    ///
    /// Brackets and single quotes may be of a URL, and may close around one: they are taken for its own, and hidden with
    /// its query, rather than that some of it is left.
    mutating func urls() {
        var url = nextURL(0)
        // What ends the URL.
        var stop = 0
        while let (_, at) = url {
            if stop < at {
                stop = nextEnd(at, marks: Self.urlEnds, controls: true)
            }
            url = nextURL(at)
            let end = min(url?.start ?? stop, stop)
            let query = first(at, end) { $0 == UInt8(ascii: "?") || $0 == UInt8(ascii: "#") } ?? end
            if let user = userEnd(at, query) {
                hide(at, user)
            }
            if query < end {
                parts.append(Part(from: query, to: stop, isQuery: true))
                url = nextURL(stop)
            }
        }
    }

    /// Where the user and the password of a URL end, of what it is from after its "://" to its query. nil, when it has
    /// none that can be told.
    private func userEnd(_ from: Int, _ end: Int) -> Int? {
        let hostEnd = first(from, end) { $0 == Byte.slash } ?? end
        if let user = lastAt(from, hostEnd) {
            return user
        }
        guard let port = first(from, hostEnd, where: { $0 == Byte.colon }) else {
            return nil
        }
        // What comes right after a port may be the line's: "not handed over to http://host:7740: why".
        let after = first(port + 1, hostEnd) { !isDigit($0) } ?? hostEnd
        if after > port + 1, text[after..<hostEnd].allSatisfy(Self.portEnds.contains) {
            return nil
        }
        // After the ":" is no port, but a password with a "/" or a "?" that should have been encoded. With a "?", the "@"
        // is after it, and nothing tells what the host is; but an address of IPv6 has such a ":" itself.
        return lastAt(from, end) ?? (text[from] == UInt8(ascii: "[") ? nil : hostEnd)
    }

    // MARK: Values

    /// The end of the word that is at `from`.
    private func endOfWord(_ from: Int) -> Int {
        first(from, count) { !isWord($0) } ?? count
    }

    /// Past the blanks at `from`, and past line breaks, if `lines` says so.
    private func pastBlanks(_ from: Int, lines: Bool) -> Int {
        first(from, count) { byte in
            let blank = byte == UInt8(ascii: " ") || byte == UInt8(ascii: "\t")
            return !(blank || (lines && (byte == Byte.carriageReturn || byte == Byte.lineFeed)))
        } ?? count
    }

    /// A quote, with the backslashes before it: within a string within a string, it is written `\"`.
    private struct Quote: Equatable {
        let mark: UInt8
        let slashes: Int

        static func isMark(_ byte: UInt8) -> Bool {
            byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "'")
        }
    }

    /// The quote at `from`, and where it ends.
    private func quoteAt(_ from: Int) -> (quote: Quote, past: Int)? {
        let mark = first(from, count) { $0 != Byte.backslash } ?? count
        guard mark < count, Quote.isMark(text[mark]) else {
            return nil
        }
        return (Quote(mark: text[mark], slashes: mark - from), mark + 1)
    }

    /// The quote that ends just before `end`.
    private func quoteBefore(_ end: Int) -> Quote? {
        guard end > 0, Quote.isMark(text[end - 1]) else {
            return nil
        }
        var start = end - 1
        while start > 0, text[start - 1] == Byte.backslash {
            start -= 1
        }
        return Quote(mark: text[end - 1], slashes: end - 1 - start)
    }

    /// Where the quote that closes `quote` starts, from `from` on. One within what is quoted has more backslashes. Where
    /// the text ends when there is none, or the line, if it may not go on past that; then it is not `closed`.
    private func closing(_ quote: Quote, _ from: Int, inLine: Bool) -> (at: Int, closed: Bool) {
        var slashes = 0
        var index = from
        while index < count {
            let byte = text[index]
            if byte == Byte.backslash {
                slashes += 1
                index += 1
                continue
            }
            if inLine && (byte == Byte.carriageReturn || byte == Byte.lineFeed) {
                return (index, false)
            }
            if byte == quote.mark && slashes % (2 * (quote.slashes + 1)) == quote.slashes {
                return (index - quote.slashes, true)
            }
            slashes = 0
            index += 1
        }
        return (count, false)
    }

    /// Where the value of the key that ends at `end` starts, whether the key was in quotes, and what is between them (":"
    /// or "="). nil when it is no key. JSON may have a line break on either side of its ":".
    private func valueAfter(_ end: Int) -> (at: Int, quoted: Bool, between: UInt8)? {
        let quote = quoteAt(end)
        let quoted = quote != nil
        let sign = pastBlanks(quote?.past ?? end, lines: quoted)
        guard sign < count, text[sign] == Byte.colon || text[sign] == Byte.equals else {
            return nil
        }
        // A path of Rust or C++: token::Kind.
        if text[sign] == Byte.colon, sign + 1 < count, text[sign + 1] == Byte.colon {
            return nil
        }
        // == and =>, too.
        let past = first(sign + 1, count) { $0 != Byte.equals && $0 != UInt8(ascii: ">") } ?? count
        return (pastBlanks(past, lines: quoted), quoted, text[sign])
    }

    private func isScheme(_ from: Int, _ to: Int) -> Bool {
        (to - from == 6 && ends(from, to, with: Array("bearer".utf8)))
            || (to - from == 5 && ends(from, to, with: Array("basic".utf8)))
    }

    /// The quote that the value at `value` of a scheme that ends at `end` is in, and where what it quotes starts.
    private func quotedValue(_ end: Int, _ value: Int, around: Quote?) -> (quote: Quote, past: Int)? {
        guard value > end, let found = quoteAt(value), found.quote != around else {
            return nil
        }
        return found
    }

    /// A place, and where what starts there ends: for each place up to there it is the same, and not looked for again. So
    /// many keys within one value take no longer than one.
    private typealias Ending = (from: Int, end: Int)

    /// Where the value at `from` that is not in quotes ends.
    private func valueEnd(_ from: Int, _ seen: inout Ending?) -> Int {
        if let seen, (seen.from...seen.end).contains(from) {
            return seen.end
        }
        let end = nextEnd(from, marks: Self.valueEnds, controls: false)
        seen = (from, end)
        return end
    }

    private func lineEnd(_ from: Int, _ seen: inout Ending?) -> Int {
        if let seen, (seen.from...seen.end).contains(from) {
            return seen.end
        }
        let end = first(from, count) { $0 == Byte.carriageReturn || $0 == Byte.lineFeed } ?? count
        seen = (from, end)
        return end
    }

    /// The end of the word at `from` that a value is, with its scheme (`Bearer x`, `Bearer "x"`). `around`: the quote that
    /// what it is in starts with, which is not one of the value's.
    private func valueEnd(_ from: Int, around: Quote?, _ seen: inout Ending?) -> Int {
        let wordEnd = valueEnd(from, &seen)
        guard isScheme(from, wordEnd) else {
            return wordEnd
        }
        let value = pastBlanks(wordEnd, lines: false)
        guard let (quote, inner) = quotedValue(wordEnd, value, around: around) else {
            return valueEnd(value, &seen)
        }
        let close = closing(quote, inner, inLine: false)
        return close.closed ? close.at + quote.slashes + 1 : close.at
    }

    /// The next word from `from` on.
    private func nextWord(_ from: Int) -> (from: Int, to: Int)? {
        first(from, count, where: isWord).map { ($0, endOfWord($0)) }
    }

    /// Hides what follows Bearer and Basic.
    mutating func schemes() {
        var seen: Ending?
        var index = 0
        while let (from, to) = nextWord(index) {
            index = to
            let value = pastBlanks(to, lines: false)
            guard value > to, isScheme(from, to) else {
                continue
            }
            let around = quoteBefore(from)
            if let (quote, inner) = quotedValue(to, value, around: around) {
                hideValue(inner, closing(quote, inner, inLine: false).at)
            } else {
                hideValue(value, valueEnd(value, around: around, &seen))
            }
        }
    }

    /// Hides the values of the keys, each by itself: what is of one value may be the name of another key, whose value
    /// follows.
    mutating func keys(queries: [Part]) {
        var seen: Ending?
        var seenLine: Ending?
        var query = 0
        var index = 0
        while let (from, to) = nextWord(index) {
            index = to
            var ofLine = Self.lineKeys.contains { ends(from, to, with: $0) }
            guard ofLine || Self.wordKeys.contains(where: { ends(from, to, with: $0) }),
                  let (value, keyQuoted, between) = valueAfter(to)
            else {
                continue
            }
            // Within the query of a URL, `cookie=x` has the line go on after it.
            while query < queries.count, queries[query].to <= from {
                query += 1
            }
            ofLine = ofLine && (query == queries.count || from < queries[query].from)
            let around = keyQuoted ? nil : quoteBefore(from)
            if let (quote, inner) = quoteAt(value), !ofLine || keyQuoted || between == Byte.equals {
                // `Cookie: "a"; b` goes on to the end of the line; `"cookie":"a"` and `cookie="a"` do not.
                hideValue(inner, closing(quote, inner, inLine: false).at)
            } else if !ofLine {
                hideValue(value, valueEnd(value, around: around, &seen))
            } else if let around {
                // `'Cookie: a'`: to the quote that closes what the header is in.
                hideValue(value, closing(around, value, inLine: true).at)
            } else {
                hideValue(value, lineEnd(value, &seenLine))
            }
        }
    }

    private mutating func hideValue(_ from: Int, _ to: Int) {
        if to > from {
            hide(from, to)
        }
    }

    // MARK: Shapes

    mutating func shapes() {
        var index = 0
        while index < count {
            guard isWord(text[index]) else {
                index += 1
                continue
            }
            let from = index
            index = endOfWord(from)
            if let end = dotted(from, index) {
                index = end
            } else if !beginsAsKey(from, index) {
                // A folder may have any name: within a path, only what begins as a key does is hidden.
                let inPath = (from > 0 && isSlash(text[from - 1])) || (index < count && isSlash(text[index]))
                if inPath || !looksLikeToken(from, index) {
                    continue
                }
            }
            hide(from, index)
        }
    }

    private func isSlash(_ byte: UInt8) -> Bool {
        byte == Byte.slash || byte == Byte.backslash
    }

    /// The end of a JWT (eyJ….eyJ….…) or of a token of Google (ya29.…) whose first word is from `from` to `end`.
    private func dotted(_ from: Int, _ end: Int) -> Int? {
        func next(_ end: Int) -> Int? {
            end < count && text[end] == UInt8(ascii: ".") ? endOfWord(end + 1) : nil
        }
        let jwt = Array("eyJ".utf8)
        if starts(from, end, with: jwt) {
            guard let second = next(end), starts(end + 1, second, with: jwt) else {
                return nil
            }
            return next(second)
        }
        guard end - from == 4, starts(from, end, with: Array("ya29".utf8)), var last = next(end), last > end + 1 else {
            return nil
        }
        while let further = next(last), further > last + 1 {
            last = further
        }
        return last
    }

    /// An API key, by how it begins.
    private func beginsAsKey(_ from: Int, _ to: Int) -> Bool {
        let length = to - from
        let begins = { (start: String) in starts(from, to, with: Array(start.utf8)) }
        return (length >= 20 && begins("sk-"))
            || Self.keyStarts.contains { length > $0.count && starts(from, to, with: $0) }
            || (length > 5 && begins("xox") && isAlphanumeric(text[from + 3]) && text[from + 4] == UInt8(ascii: "-"))
            || (length == 20 && begins("AKIA") && text[from..<to].allSatisfy { isUpper($0) || isDigit($0) })
            || (length == 39 && begins("AIza"))
    }

    /// Gasho's registration code (ABCD-EF23), its tokens (32 bytes in base64url, 43 characters) and what is like them. A
    /// UUID and a commit have no capitals, and words have no digits.
    private func looksLikeToken(_ from: Int, _ to: Int) -> Bool {
        let word = text[from..<to]
        if word.count == 9, text[from + 4] == UInt8(ascii: "-") {
            let code = { (byte: UInt8) in isUpper(byte) || (isDigit(byte) && byte >= UInt8(ascii: "2")) }
            if text[from..<from + 4].allSatisfy(code), text[from + 5..<to].allSatisfy(code) {
                return true
            }
        }
        return word.count >= 32 && word.contains(where: isUpper) && word.contains(where: isLower)
            && (word.count == 43 || word.contains(where: isDigit))
    }
}
