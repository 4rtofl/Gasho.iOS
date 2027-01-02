// SPDX-FileCopyrightText: 2026 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

import Foundation

/// What the event log may have of the message the app stopped with (`failed` of web/host.mjs): a Rust panic's, or an
/// error's of the page's scripts. The message may quote anything the app was at work on, so it is not searched for what
/// must not be logged; only what is known to be harmless is kept:
///
/// - `place`: where in the source it panicked, without the folders of the machine that built it;
/// - `reason`: its plain English words and small numbers, up to the first thing quoted from elsewhere or the first word
///   that a secret may follow. Anything else (a URL, a token, a file's name, Japanese) is an `…`.
enum StopReason {
    private static let maxWords = 40
    private static let secrets = ["cookie", "token", "authorization", "bearer", "password", "secret", "credential"]

    static func loggable(_ message: String) -> [String: String] {
        var fields: [String: String] = [:]
        var text = message.prefix(4000)
        if let panic = text.firstMatch(of: #/panicked at (\S+\.rs:\d{1,6}:\d{1,6}):?/#), !panic.1.contains("://") {
            // The crate's folder and the path in it.
            fields["place"] = panic.1.split(separator: "/").suffix(4).joined(separator: "/")
            text = text[panic.range.upperBound...]
        }
        fields["reason"] = words(String(text))
        return fields
    }

    private static func words(_ text: String) -> String {
        var kept: [String] = []
        for raw in beforeQuotes(text).split(whereSeparator: \.isWhitespace) {
            let word = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\"'`()[]{}<>,;:.!?"))
            let lower = raw.lowercased()
            if kept.count == maxWords || secrets.contains(where: { lower.contains($0) }) {
                kept.append("…")
                break
            }
            if word.wholeMatch(of: #/[A-Za-z]{1,20}(::[A-Za-z_]{1,20}){0,3}|\d{1,6}/#) != nil {
                kept.append(word)
            } else if kept.last != "…" {
                kept.append("…")
            }
        }
        return kept.joined(separator: " ")
    }

    /// The text up to what it quotes: a string Rust could not cut is after ` of ` or ` when slicing `, in backticks, as
    /// Gasho.Daemon's gasho-log has it (`without_quoted`); others are in double quotes. Only an error that is itself a
    /// text (`value: "Unable to …"`) is kept, up to its own end or first quote.
    private static func beforeQuotes(_ text: String) -> String {
        let quoted = [" of `", " when slicing `"].compactMap { text.range(of: $0)?.lowerBound }.min()
        let uncut = text[..<(quoted ?? text.endIndex)]
        let parts = uncut.split(separator: "\"", omittingEmptySubsequences: false)
        guard parts.count > 1, parts[0].hasSuffix(": ") else {
            return String(parts.first ?? "")
        }
        return "\(parts[0])\(parts[1])"
    }
}
