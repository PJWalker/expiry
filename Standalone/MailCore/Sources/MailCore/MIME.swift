import Foundation

public enum MailDates {
    private static func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = format
        return f
    }
    private static let imap = formatter("d-MMM-yyyy HH:mm:ss Z")
    private static let imapDay = formatter("d-MMM-yyyy")
    private static let headerFormats = [
        "EEE, d MMM yyyy HH:mm:ss Z", "d MMM yyyy HH:mm:ss Z", "EEE, d MMM yyyy HH:mm Z",
        "EEE, d MMM yyyy HH:mm:ss zzz", "d MMM yyyy HH:mm:ss zzz",
    ].map(formatter)

    public static func internalDate(_ s: String) -> Date? { imap.date(from: s.trimmingCharacters(in: .whitespaces)) }

    /// Day in the form SEARCH SINCE wants.
    public static func searchDay(_ d: Date) -> String { imapDay.string(from: d) }

    public static func header(_ s: String) -> Date? {
        // Drop a trailing comment such as "(PDT)".
        let clean = s.replacingOccurrences(of: #"\s*\([^)]*\)\s*$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        for f in headerFormats { if let d = f.date(from: clean) { return d } }
        return nil
    }

    /// RFC 5322 date, in the sender's own time zone.
    public static func format(_ d: Date, timeZone: TimeZone = .current) -> String {
        let f = formatter("EEE, d MMM yyyy HH:mm:ss Z")
        f.timeZone = timeZone
        return f.string(from: d)
    }
}

public struct Address: Codable, Hashable, Sendable {
    public var name: String
    public var email: String

    public init(name: String = "", email: String) { self.name = name; self.email = email }

    public var display: String { name.isEmpty ? email : name }
    /// "Jane Doe <jane@example.com>", for editing.
    public var full: String {
        guard !name.isEmpty else { return email }
        let special = name.contains { "()<>[]:;@\\,.\"".contains($0) }
        let shown = special ? "\"" + name.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" : name
        return "\(shown) <\(email)>"
    }

    /// Parses a header or typed list. Commas in quoted names and comments don't split.
    public static func parseList(_ s: String) -> [Address] {
        var pieces: [String] = [], current = "", quoted = false, angle = false, comment = 0, escaped = false
        for c in s {
            if escaped { current.append(c); escaped = false; continue }
            switch c {
            case "\\" where quoted: escaped = true; current.append(c)
            case "\"": quoted.toggle(); current.append(c)
            case "(" where !quoted: comment += 1
            case ")" where !quoted: comment = max(0, comment - 1)
            case "<" where !quoted && comment == 0: angle = true; current.append(c)
            case ">" where !quoted && comment == 0: angle = false; current.append(c)
            case "," where !quoted && !angle && comment == 0, ";" where !quoted && !angle && comment == 0:
                pieces.append(current); current = ""
            case ":" where !quoted && !angle && comment == 0: current = ""   // group name
            default: if comment == 0 { current.append(c) }
            }
        }
        pieces.append(current)
        return pieces.compactMap(parseOne)
    }

    private static func parseOne(_ raw: String) -> Address? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if let l = s.lastIndex(of: "<"), let r = s.lastIndex(of: ">"), l < r {
            var name = String(s[..<l]).trimmingCharacters(in: .whitespaces)
            if name.count >= 2, name.hasPrefix("\""), name.hasSuffix("\"") {
                name = String(name.dropFirst().dropLast())
                    .replacingOccurrences(of: #"\\(.)"#, with: "$1", options: .regularExpression)
            }
            let email = String(s[s.index(after: l)..<r]).trimmingCharacters(in: .whitespaces)
            return Address(name: EncodedWord.decode(name), email: email)
        }
        return Address(email: s)
    }

    /// Good enough to catch typing mistakes, and refuses anything that could break an SMTP command.
    public var isValid: Bool {
        email.range(of: #"^[^\s<>@,;"]+@[^\s<>@,;"]+$"#, options: .regularExpression) != nil
    }
}

public enum Charset {
    public static func decode(_ data: Data, _ name: String?) -> String {
        let n = (name ?? "utf-8").trimmingCharacters(in: CharacterSet(charactersIn: "\"' ")).lowercased()
        if n == "utf-8" || n == "us-ascii" || n.isEmpty {
            // Mislabelled Latin-1 is common, so don't lose those characters.
            return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252) ?? String(decoding: data, as: UTF8.self)
        }
        let cf = CFStringConvertIANACharSetNameToEncoding(n as CFString)
        if cf != kCFStringEncodingInvalidId {
            let enc = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
            if let s = String(data: data, encoding: enc) { return s }
        }
        return String(decoding: data, as: UTF8.self)
    }
}

/// RFC 2047 encoded words in headers: =?utf-8?Q?...?=
public enum EncodedWord {
    private static let pattern = try! NSRegularExpression(pattern: #"=\?([^?\s]+)\?([BbQq])\?([^?]*)\?="#)

    public static func decode(_ s: String) -> String {
        guard s.contains("=?") else { return s }
        let ns = s as NSString
        var out = "", last = 0
        // Neighbouring words in one charset are joined as bytes: a character may span two words.
        var pending = Data(), charset = ""
        func flush() { if !pending.isEmpty { out += Charset.decode(pending, charset); pending = Data() } }
        for m in pattern.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            let between = ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let isGap = last > 0 && between.allSatisfy(\.isWhitespace)
            if !isGap { flush(); out += between }
            let cs = ns.substring(with: m.range(at: 1)).split(separator: "*").first.map(String.init) ?? "utf-8"
            if cs.lowercased() != charset.lowercased() { flush() }
            charset = cs
            let text = ns.substring(with: m.range(at: 3))
            if ns.substring(with: m.range(at: 2)).uppercased() == "B" {
                pending.append(TransferEncoding.base64(Data(text.utf8)))
            } else {
                pending.append(TransferEncoding.quotedPrintable(Data(text.replacingOccurrences(of: "_", with: " ").utf8)))
            }
            last = m.range.location + m.range.length
        }
        flush()
        return out + ns.substring(from: last)
    }

    public static func encode(_ s: String) -> String {
        guard s.unicodeScalars.contains(where: { $0.value > 126 || $0.value < 32 }) else { return s }
        var words: [String] = [], chunk = ""
        for c in s {
            if (chunk + String(c)).utf8.count > 42 { words.append(chunk); chunk = "" }
            chunk.append(c)
        }
        if !chunk.isEmpty { words.append(chunk) }
        return words.map { "=?utf-8?B?\(Data($0.utf8).base64EncodedString())?=" }.joined(separator: "\r\n ")
    }
}

public enum TransferEncoding {
    /// Tolerates line breaks, stray characters and truncated input.
    public static func base64(_ d: Data) -> Data {
        var valid = d.filter { c in
            (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || (c >= 48 && c <= 57) || c == 43 || c == 47
        }
        valid.removeLast(valid.count % 4 == 1 ? 1 : 0)
        while valid.count % 4 != 0 { valid.append(61) }
        return Data(base64Encoded: valid) ?? Data()
    }

    public static func quotedPrintable(_ d: Data) -> Data {
        let b = [UInt8](d)
        var out: [UInt8] = []
        out.reserveCapacity(b.count)
        var i = 0
        func hex(_ c: UInt8) -> UInt8? {
            switch c {
            case 48...57: c - 48
            case 65...70: c - 55
            case 97...102: c - 87
            default: nil
            }
        }
        while i < b.count {
            if b[i] == 61 {
                if i + 2 < b.count, b[i + 1] == 13, b[i + 2] == 10 { i += 3; continue }
                if i + 1 < b.count, b[i + 1] == 10 { i += 2; continue }
                if i + 2 < b.count, let h = hex(b[i + 1]), let l = hex(b[i + 2]) { out.append(h << 4 | l); i += 3; continue }
            }
            out.append(b[i]); i += 1
        }
        return Data(out)
    }
}

/// A parsed MIME entity.
public struct MIMEPart: Sendable {
    public var headers: [(name: String, value: String)]
    public var type: String                 // "text/plain", lower case
    public var parameters: [String: String]
    public var body: Data                   // still transfer-encoded
    public var children: [MIMEPart]

    public func header(_ name: String) -> String? {
        headers.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    public var decoded: Data {
        switch header("Content-Transfer-Encoding")?.trimmingCharacters(in: .whitespaces).lowercased() {
        case "base64": TransferEncoding.base64(body)
        case "quoted-printable": TransferEncoding.quotedPrintable(body)
        default: body
        }
    }

    public var text: String { Charset.decode(decoded, parameters["charset"]) }

    public var contentID: String? { header("Content-ID")?.trimmingCharacters(in: CharacterSet(charactersIn: "<> ")) }

    public var filename: String? {
        let disposition = Self.parseParameters(header("Content-Disposition") ?? "").parameters
        guard let raw = disposition["filename"] ?? parameters["name"] else { return nil }
        // Never trust a path from a message.
        let name = EncodedWord.decode(raw).replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .filter { !$0.isNewline }
        return name.hasPrefix(".") ? "_" + name : name
    }

    public var isAttachment: Bool {
        guard children.isEmpty else { return false }
        let disposition = (header("Content-Disposition") ?? "").lowercased()
        if disposition.hasPrefix("attachment") { return true }
        if type.hasPrefix("text/plain") || type.hasPrefix("text/html") { return filename != nil && disposition.hasPrefix("inline") == false }
        return contentID == nil && !type.hasPrefix("multipart/")
    }

    // MARK: Parsing

    public static func parse(_ data: Data, depth: Int = 0) -> MIMEPart {
        let bytes = [UInt8](data)
        let (headers, bodyStart) = parseHeaders(bytes)
        let raw = headers.first { $0.name.lowercased() == "content-type" }?.value ?? "text/plain"
        let (type, params) = parseParameters(raw)
        let body = Data(bytes[min(bodyStart, bytes.count)...])
        var part = MIMEPart(headers: headers, type: type.isEmpty ? "text/plain" : type, parameters: params, body: body, children: [])
        if type.hasPrefix("multipart/"), let boundary = params["boundary"], depth < 12 {
            part.children = split([UInt8](body), boundary: boundary).map { parse($0, depth: depth + 1) }
        }
        return part
    }

    static func parseHeaders(_ b: [UInt8]) -> (headers: [(name: String, value: String)], bodyStart: Int) {
        var headers: [(name: String, value: String)] = []
        var i = 0
        while i < b.count {
            var e = i
            while e < b.count, b[e] != 10 { e += 1 }
            var lineEnd = e
            if lineEnd > i, b[lineEnd - 1] == 13 { lineEnd -= 1 }
            let next = min(e + 1, b.count)
            if lineEnd == i { return (headers, next) }
            let line = Charset.decode(Data(b[i..<lineEnd]), nil)
            if b[i] == 32 || b[i] == 9 {
                if !headers.isEmpty { headers[headers.count - 1].value += " " + line.trimmingCharacters(in: .whitespaces) }
            } else if let colon = line.firstIndex(of: ":") {
                headers.append((String(line[..<colon]).trimmingCharacters(in: .whitespaces),
                                String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)))
            }
            i = next
        }
        return (headers, b.count)
    }

    private static func split(_ b: [UInt8], boundary: String) -> [Data] {
        let marker = Array("--\(boundary)".utf8)
        var parts: [Data] = [], start: Int?, i = 0
        while i < b.count {
            var e = i
            while e < b.count, b[e] != 10 { e += 1 }
            let next = min(e + 1, b.count)
            if b.count - i >= marker.count, b[i] == 45, b[i..<(i + marker.count)].elementsEqual(marker) {
                let tail = String(decoding: b[(i + marker.count)..<max(i + marker.count, e)], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                if tail.isEmpty || tail == "--" {
                    if let s = start {
                        var end = i   // the line break before a boundary belongs to the boundary
                        if end > s, b[end - 1] == 10 { end -= 1 }
                        if end > s, b[end - 1] == 13 { end -= 1 }
                        parts.append(Data(b[s..<end]))
                    }
                    start = tail == "--" ? nil : next
                    if tail == "--" { return parts }
                }
            }
            i = next
        }
        if let s = start, s < b.count { parts.append(Data(b[s...])) }   // truncated message
        return parts
    }

    /// "text/plain; charset=utf-8" -> type and parameters, including RFC 2231 names (filename*0*=).
    static func parseParameters(_ s: String) -> (value: String, parameters: [String: String]) {
        var fields: [String] = [], current = "", quoted = false, escaped = false
        for c in s {
            if escaped { current.append(c); escaped = false; continue }
            if c == "\\", quoted { escaped = true; continue }
            if c == "\"" { quoted.toggle(); continue }
            if c == ";", !quoted { fields.append(current); current = "" } else { current.append(c) }
        }
        fields.append(current)
        var simple: [String: String] = [:], extended: [String: [(Int, String, Bool)]] = [:]
        for f in fields.dropFirst() {
            guard let eq = f.firstIndex(of: "=") else { continue }
            let key = f[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
            let value = f[f.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if key.contains("*") {
                let bits = key.split(separator: "*", omittingEmptySubsequences: false)
                let index = bits.count > 1 ? Int(bits[1]) ?? 0 : 0
                extended[String(bits[0]), default: []].append((index, value, key.hasSuffix("*")))
            } else {
                simple[key] = value
            }
        }
        for (key, pieces) in extended {
            var charset = "utf-8", bytes = Data()
            for (n, piece) in pieces.sorted(by: { $0.0 < $1.0 }).enumerated() {
                var v = piece.1
                if piece.2 {
                    if n == 0 {
                        let q = v.split(separator: "'", maxSplits: 2, omittingEmptySubsequences: false)
                        if q.count == 3 { charset = String(q[0]); v = String(q[2]) }
                    }
                    bytes.append(TransferEncoding.quotedPrintable(Data(v.replacingOccurrences(of: "%", with: "=").utf8)))
                } else {
                    bytes.append(Data(v.utf8))
                }
            }
            simple[key] = Charset.decode(bytes, charset)
        }
        return (fields[0].trimmingCharacters(in: .whitespaces).lowercased(), simple)
    }

    // MARK: Reading

    public struct Content: Sendable {
        public var html: String?
        public var plain: String?
        public var attachments: [MIMEPart] = []
        /// Inline images by Content-ID.
        public var inline: [String: MIMEPart] = [:]
    }

    public var content: Content {
        var c = Content()
        collect(into: &c)
        return c
    }

    private func collect(into c: inout Content) {
        if type == "multipart/alternative" {
            // The last alternative is the richest, but keep both the plain and the HTML one.
            for child in children { child.collect(into: &c) }
        } else if !children.isEmpty {
            for child in children { child.collect(into: &c) }
        } else if isAttachment {
            c.attachments.append(self)
            if let id = contentID { c.inline[id] = self }   // some clients mark inline images as attachments
        } else if type == "text/html" {
            c.html = (c.html ?? "") + text
        } else if type == "text/plain" {
            c.plain = c.plain.map { $0 + "\n" + text } ?? text
        } else if let id = contentID {
            c.inline[id] = self
            if !type.hasPrefix("image/") { c.attachments.append(self) }
        }
    }
}

public enum PlainText {
    /// Readable text of a message, for previews, quoting and the on-device model.
    public static func extract(_ part: MIMEPart) -> String {
        let c = part.content
        if let p = c.plain, !p.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return tidy(p) }
        return tidy(c.html.map(fromHTML) ?? "")
    }

    public static func snippet(_ s: String, limit: Int = 300) -> String {
        String(s.replacingOccurrences(of: #"[\s\x{200B}\x{200C}\x{034F}\x{00AD}\x{FEFF}]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces).prefix(limit))
    }

    static func tidy(_ s: String) -> String {
        s.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: #"\n[ \t]*(\n[ \t]*){2,}"#, with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func fromHTML(_ html: String) -> String {
        var s = html
        for (pattern, with) in [
            (#"(?is)<!--.*?-->"#, ""), (#"(?is)<(script|style|head|title)\b[^>]*>.*?</\1>"#, ""),
            // Truncated previews can end inside a style block.
            (#"(?is)<(style|head)\b[^>]*>(?!.*</\1>).*$"#, ""),
            (#"\s+"#, " "), (#"(?i)<br\s*/?>|</(p|div|tr|h[1-6]|li|table)>"#, "\n"), (#"<[^>]*>?"#, " "),
        ] {
            s = s.replacingOccurrences(of: pattern, with: with, options: .regularExpression)
        }
        return entities(s).replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #" ?\n ?"#, with: "\n", options: .regularExpression)
    }

    static func entities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        let named = ["nbsp": " ", "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "rsquo": "’", "lsquo": "‘",
                     "ldquo": "“", "rdquo": "”", "ndash": "–", "mdash": "—", "hellip": "…", "copy": "©", "reg": "®",
                     "trade": "™", "zwnj": "", "zwj": "", "shy": "", "bull": "•", "middot": "·", "euro": "€", "pound": "£"]
        var out = "", rest = Substring(s)
        while let amp = rest.firstIndex(of: "&") {
            out += rest[..<amp]
            let tail = rest[amp...].prefix(12)
            guard let semi = tail.firstIndex(of: ";") else { out += "&"; rest = rest[rest.index(after: amp)...]; continue }
            let name = String(rest[rest.index(after: amp)..<semi])
            var value = named[name]
            if name.hasPrefix("#") {
                let digits = name.dropFirst()
                let code = digits.lowercased().hasPrefix("x") ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
                value = code.flatMap(UnicodeScalar.init).map { String($0) }
            }
            out += value ?? String(rest[amp...semi])
            rest = rest[rest.index(after: semi)...]
        }
        return out + rest
    }
}

/// A message being written.
public struct OutgoingMessage: Codable, Hashable, Sendable {
    public struct Attachment: Codable, Hashable, Sendable, Identifiable {
        public var id = UUID()
        public var name: String
        public var type: String
        public var data: Data
        public init(name: String, type: String, data: Data) { self.name = name; self.type = type; self.data = data }
    }
    public var from: Address
    public var to: [Address] = []
    public var cc: [Address] = []
    public var bcc: [Address] = []
    public var subject = ""
    public var body = ""
    /// The formatted version, as `RichText` writes it. Nil if there is no formatting: the message is then plain text only.
    public var html: String?
    public var attachments: [Attachment] = []
    public var inReplyTo: String?
    public var references: [String] = []
    public var messageID: String

    public init(from: Address) {
        self.from = from
        messageID = Self.newMessageID(for: from)
    }

    static func newMessageID(for a: Address) -> String {
        "\(UUID().uuidString.lowercased())@\(a.email.split(separator: "@").last.map(String.init) ?? "localhost")"
    }

    public var recipients: [Address] { to + cc + bcc }

    /// - includeBcc: only for drafts. Sent mail must not reveal Bcc recipients.
    public func encoded(date: Date = Date(), includeBcc: Bool = false, boundary: String = "expiry-\(UUID().uuidString)") -> Data {
        // A line break in a header value would let it inject further headers.
        func clean(_ s: String) -> String { String(s.map { $0.isNewline ? " " : $0 }) }
        func list(_ a: [Address]) -> String {
            a.map { addr in
                let email = clean(addr.email)
                guard !addr.name.isEmpty else { return email }
                let name = clean(addr.name)
                let encoded = EncodedWord.encode(name)
                return encoded == name ? Address(name: name, email: email).full : "\(encoded) <\(email)>"
            }.joined(separator: ",\r\n ")
        }
        var h = "From: \(list([from]))\r\n"
        if !to.isEmpty { h += "To: \(list(to))\r\n" }
        if !cc.isEmpty { h += "Cc: \(list(cc))\r\n" }
        if includeBcc, !bcc.isEmpty { h += "Bcc: \(list(bcc))\r\n" }
        h += "Subject: \(EncodedWord.encode(clean(subject)))\r\n"
        h += "Date: \(MailDates.format(date))\r\n"
        h += "Message-ID: <\(clean(messageID))>\r\n"
        if let inReplyTo { h += "In-Reply-To: <\(clean(inReplyTo))>\r\n" }
        if !references.isEmpty { h += "References: " + references.map { "<\(clean($0))>" }.joined(separator: "\r\n ") + "\r\n" }
        h += "MIME-Version: 1.0\r\n"

        let text = body.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r\n") + "\r\n"
        func part(_ type: String, _ s: String) -> String {
            "Content-Type: \(type); charset=utf-8\r\nContent-Transfer-Encoding: base64\r\n\r\n" + Self.wrap(Data(s.utf8))
        }
        var textPart = part("text/plain", text)
        if let html {
            // The richest version goes last. The boundary mustn't start like the outer one.
            let inner = "alt-\(boundary)"
            let page = "<!doctype html>\r\n<html><head><meta charset=\"utf-8\"></head><body style=\"font-family:-apple-system,Helvetica,Arial,sans-serif;font-size:13px\">\(html)</body></html>\r\n"
            textPart = "Content-Type: multipart/alternative; boundary=\"\(inner)\"\r\n\r\n--\(inner)\r\n" + textPart
                + "--\(inner)\r\n" + part("text/html", page) + "--\(inner)--\r\n"
        }
        guard !attachments.isEmpty else { return Data((h + textPart).utf8) }

        h += "Content-Type: multipart/mixed; boundary=\"\(boundary)\"\r\n\r\n"
        var out = Data((h + "--\(boundary)\r\n" + textPart).utf8)
        for a in attachments {
            let ascii = a.name.unicodeScalars.allSatisfy { $0.value < 127 && $0.value > 31 }
            let name = clean(a.name).replacingOccurrences(of: "\"", with: "'")
            let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_")
            let param = ascii ? "filename=\"\(name)\"" : "filename*=utf-8''\(name.addingPercentEncoding(withAllowedCharacters: allowed) ?? "file")"
            out.append(Data("--\(boundary)\r\nContent-Type: \(clean(a.type))\r\nContent-Transfer-Encoding: base64\r\nContent-Disposition: attachment; \(param)\r\n\r\n".utf8))
            out.append(Data(Self.wrap(a.data).utf8))
        }
        out.append(Data("--\(boundary)--\r\n".utf8))
        return out
    }

    private static func wrap(_ d: Data) -> String {
        d.base64EncodedString(options: [.lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed]) + "\r\n"
    }
}
