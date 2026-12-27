import Foundation

public enum IMAPValue: Equatable, Sendable {
    case atom(String)
    case string(Data)
    case list([IMAPValue])
    case null

    /// Text of an atom or string.
    public var text: String? {
        switch self {
        case .atom(let s): s
        case .string(let d): String(decoding: d, as: UTF8.self)
        case .list, .null: nil
        }
    }

    public var list: [IMAPValue]? {
        if case .list(let l) = self { return l }
        return nil
    }

    public var data: Data? {
        switch self {
        case .atom(let s): Data(s.utf8)
        case .string(let d): d
        case .list, .null: nil
        }
    }
}

public enum IMAPResponse: Equatable, Sendable {
    /// tag is nil for untagged ("*") status lines. `code` is the text between [ and ].
    case status(tag: String?, status: String, code: String?, text: String)
    case data([IMAPValue])
    case continuation(String)
}

public enum IMAPParser {
    private static let cr = UInt8(ascii: "\r"), lf = UInt8(ascii: "\n")

    /// Length of the first complete response in `buffer`, literals included, or nil if more bytes are needed.
    public static func responseLength(in buffer: [UInt8], from start: Int = 0) -> Int? {
        var pos = start
        while true {
            guard let eol = lineEnd(in: buffer, from: pos) else { return nil }
            guard let literal = literalLength(in: buffer, lineStart: pos, lineEnd: eol) else { return eol + 2 - start }
            pos = eol + 2 + literal
            if pos > buffer.count { return nil }
        }
    }

    private static func lineEnd(in b: [UInt8], from start: Int) -> Int? {
        var i = start
        while i + 1 < b.count {
            if b[i] == cr, b[i + 1] == lf { return i }
            i += 1
        }
        return nil
    }

    /// "...{123}" at the end of a line announces 123 raw bytes.
    private static func literalLength(in b: [UInt8], lineStart: Int, lineEnd: Int) -> Int? {
        guard lineEnd > lineStart, b[lineEnd - 1] == UInt8(ascii: "}") else { return nil }
        var i = lineEnd - 2
        while i >= lineStart, b[i] >= 48, b[i] <= 57 { i -= 1 }
        guard i >= lineStart, b[i] == UInt8(ascii: "{"), i < lineEnd - 2 else { return nil }
        return Int(String(decoding: b[(i + 1)..<(lineEnd - 1)], as: UTF8.self))
    }

    public static func parse(_ bytes: [UInt8]) throws -> IMAPResponse {
        var end = bytes.count
        if end >= 2, bytes[end - 2] == cr, bytes[end - 1] == lf { end -= 2 }
        if bytes.first == UInt8(ascii: "+") {
            return .continuation(String(decoding: bytes[1..<end], as: UTF8.self).trimmingCharacters(in: .whitespaces))
        }
        // Status lines carry free text, so they must not be tokenised.
        let head = String(decoding: bytes[0..<min(end, 200)], as: UTF8.self)
        let words = head.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false)
        guard words.count >= 2 else { throw MailError.protocolError(head) }
        let status = words[1].uppercased()
        if ["OK", "NO", "BAD", "BYE", "PREAUTH"].contains(status) {
            let whole = String(decoding: bytes[0..<end], as: UTF8.self)
            let parts = whole.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false)
            var text = parts.count > 2 ? String(parts[2]) : ""
            var code: String?
            if text.hasPrefix("["), let close = text.firstIndex(of: "]") {
                code = String(text[text.index(after: text.startIndex)..<close])
                text = String(text[text.index(after: close)...]).trimmingCharacters(in: .whitespaces)
            }
            return .status(tag: words[0] == "*" ? nil : String(words[0]), status: status, code: code, text: text)
        }
        guard words[0] == "*" else { throw MailError.protocolError(head) }
        var tokenizer = Tokenizer(bytes: bytes, pos: 2, end: end)
        return .data(try tokenizer.values(untilParen: false))
    }

    private struct Tokenizer {
        let bytes: [UInt8]
        var pos: Int
        let end: Int

        mutating func values(untilParen: Bool) throws -> [IMAPValue] {
            var out: [IMAPValue] = []
            while pos < end {
                switch bytes[pos] {
                case UInt8(ascii: " "):
                    pos += 1
                case UInt8(ascii: "("):
                    pos += 1
                    out.append(.list(try values(untilParen: true)))
                case UInt8(ascii: ")"):
                    pos += 1
                    if untilParen { return out }
                case UInt8(ascii: "\""):
                    out.append(.string(try quoted()))
                case UInt8(ascii: "{"):
                    out.append(.string(try literal()))
                default:
                    out.append(atom())
                }
            }
            if untilParen { throw MailError.protocolError("unbalanced parentheses") }
            return out
        }

        private mutating func quoted() throws -> Data {
            var out: [UInt8] = []
            pos += 1
            while pos < end {
                let c = bytes[pos]
                if c == UInt8(ascii: "\\"), pos + 1 < end {
                    out.append(bytes[pos + 1]); pos += 2
                } else if c == UInt8(ascii: "\"") {
                    pos += 1
                    return Data(out)
                } else {
                    out.append(c); pos += 1
                }
            }
            throw MailError.protocolError("unterminated string")
        }

        private mutating func literal() throws -> Data {
            var i = pos + 1
            while i < end, bytes[i] != UInt8(ascii: "}") { i += 1 }
            guard let n = Int(String(decoding: bytes[(pos + 1)..<i], as: UTF8.self)), i + 3 + n <= end else {
                throw MailError.protocolError("bad literal")
            }
            let start = i + 3   // skip "}\r\n"
            pos = start + n
            return Data(bytes[start..<pos])
        }

        /// Brackets may hold spaces and parentheses, as in BODY[HEADER.FIELDS (FROM)].
        private mutating func atom() -> IMAPValue {
            let start = pos
            var depth = 0
            while pos < end {
                let c = bytes[pos]
                if c == UInt8(ascii: "[") { depth += 1 }
                if c == UInt8(ascii: "]") { depth -= 1 }
                if depth <= 0, c == UInt8(ascii: " ") || c == UInt8(ascii: "(") || c == UInt8(ascii: ")") { break }
                pos += 1
            }
            let s = String(decoding: bytes[start..<pos], as: UTF8.self)
            return s.uppercased() == "NIL" ? .null : .atom(s)
        }
    }
}

/// Sets of UIDs in IMAP notation, e.g. "1:4,9".
public enum UIDSet {
    public static func encode(_ uids: [UInt32]) -> String {
        var parts: [String] = []
        var run: (UInt32, UInt32)?
        for u in Set(uids).sorted() {
            if let r = run, u == r.1 + 1 { run = (r.0, u); continue }
            if let r = run { parts.append(r.0 == r.1 ? "\(r.0)" : "\(r.0):\(r.1)") }
            run = (u, u)
        }
        if let r = run { parts.append(r.0 == r.1 ? "\(r.0)" : "\(r.0):\(r.1)") }
        return parts.joined(separator: ",")
    }

    public static func decode(_ s: String) -> [UInt32] {
        s.split(separator: ",").flatMap { part -> [UInt32] in
            let ends = part.split(separator: ":").compactMap { UInt32($0) }
            if ends.count == 1 { return ends }
            guard ends.count == 2, max(ends[0], ends[1]) - min(ends[0], ends[1]) < 1_000_000 else { return [] }
            return Array(min(ends[0], ends[1])...max(ends[0], ends[1]))
        }
    }
}

/// IMAP's modified UTF-7, used for mailbox and Gmail label names (RFC 3501, 5.1.3).
public enum ModifiedUTF7 {
    public static func encode(_ s: String) -> String {
        var out = ""
        var pending: [UInt16] = []
        func flush() {
            guard !pending.isEmpty else { return }
            let data = Data(pending.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] })
            out += "&" + data.base64EncodedString().replacingOccurrences(of: "=", with: "")
                .replacingOccurrences(of: "/", with: ",") + "-"
            pending = []
        }
        for scalar in s.unicodeScalars {
            if scalar.value >= 0x20, scalar.value <= 0x7E {
                flush()
                out += scalar == "&" ? "&-" : String(scalar)
            } else {
                pending += Array(String(scalar).utf16)
            }
        }
        flush()
        return out
    }

    public static func decode(_ s: String) -> String {
        var out = ""
        var rest = Substring(s)
        while let amp = rest.firstIndex(of: "&") {
            out += rest[..<amp]
            let after = rest.index(after: amp)
            guard let dash = rest[after...].firstIndex(of: "-") else { return out + rest[amp...] }
            let coded = rest[after..<dash]
            if coded.isEmpty {
                out += "&"
            } else {
                var b64 = coded.replacingOccurrences(of: ",", with: "/")
                while b64.count % 4 != 0 { b64 += "=" }
                guard let data = Data(base64Encoded: b64) else { return s }
                let bytes = [UInt8](data)
                let units = stride(from: 0, to: bytes.count - 1, by: 2).map { UInt16(bytes[$0]) << 8 | UInt16(bytes[$0 + 1]) }
                out += String(decoding: units, as: UTF16.self)
            }
            rest = rest[rest.index(after: dash)...]
        }
        return out + rest
    }
}
