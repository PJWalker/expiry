import Foundation

/// What's typed in the search field: words, and filters written as in Gmail, such as `from:maya has:attachment -is:read`.
public struct SearchQuery: Hashable, Sendable {
    enum Condition: Hashable, Sendable {
        case text(String), from(String), to(String), subject(String), label(String)
        case hasAttachment, unread, flagged
        /// A filter only Gmail knows, such as `filename:pdf`. Other servers just look for the word.
        case gmailOnly(String, String)
        /// Before the start of a day, and from the start of a day on.
        case before(Date), since(Date)
    }
    struct Term: Hashable, Sendable {
        var condition: Condition
        var isNegated = false
    }
    private(set) var terms: [Term] = []

    public var isEmpty: Bool { terms.isEmpty }

    // MARK: Parsing

    public init(_ s: String, now: Date = Date(), calendar: Calendar = .current) {
        for token in Self.tokens(s) {
            var word = token.text, isNegated = false
            if !token.isQuoted, word.hasPrefix("-"), word.count > 1 { word.removeFirst(); isNegated = true }
            guard !word.isEmpty else { continue }
            if !token.isQuoted, let colon = word.firstIndex(of: ":"), colon != word.startIndex {
                let value = String(word[word.index(after: colon)...])
                switch Self.filter(word[..<colon].lowercased(), value, now, calendar) {
                case .term(var t):
                    if isNegated { t.isNegated.toggle() }
                    // "Not before" is simply "since".
                    if t.isNegated {
                        if case .before(let d) = t.condition { t = Term(condition: .since(d)) }
                        else if case .since(let d) = t.condition { t = Term(condition: .before(d)) }
                    }
                    terms.append(t)
                    continue
                case .unfinished: continue
                case .notAFilter: break
                }
            }
            terms.append(Term(condition: .text(word.lowercased()), isNegated: isNegated))
        }
    }

    private enum Parsed { case term(Term), unfinished, notAFilter }

    private static func filter(_ name: String, _ raw: String, _ now: Date, _ calendar: Calendar) -> Parsed {
        let v = raw.lowercased()
        func text(_ make: (String) -> Condition) -> Parsed { v.isEmpty ? .unfinished : .term(Term(condition: make(v))) }
        // While it's being typed, a value that isn't one yet shouldn't empty the list.
        func date(_ d: Date?, _ make: (Date) -> Condition) -> Parsed { d.map { .term(Term(condition: make($0))) } ?? .unfinished }
        switch name {
        case "from": return text { .from($0) }
        case "to", "cc": return text { .to($0) }
        case "subject": return text { .subject($0) }
        case "in" where ["all", "anywhere"].contains(v): return .unfinished   // a search covers all mail anyway
        case "label", "in": return text { .label($0) }
        case "filename", "larger", "smaller", "size", "list", "category", "deliveredto", "bcc": return text { .gmailOnly(name, $0) }
        case "has":
            return ["attachment", "attachments"].contains(v) ? .term(Term(condition: .hasAttachment)) : .unfinished
        case "is":
            switch v {
            case "unread": return .term(Term(condition: .unread))
            case "read": return .term(Term(condition: .unread, isNegated: true))
            case "flagged", "starred": return .term(Term(condition: .flagged))
            case "unflagged", "unstarred": return .term(Term(condition: .flagged, isNegated: true))
            default: return .unfinished
            }
        case "before", "older": return date(day(v, calendar)) { .before($0) }
        case "after", "newer": return date(day(v, calendar)) { .since($0) }
        case "older_than": return date(ago(v, now, calendar)) { .before($0) }
        case "newer_than": return date(ago(v, now, calendar)) { .since($0) }
        default: return .notAFilter   // "re:", "https://…"
        }
    }

    /// 2026-12-27 or 2026/12/27.
    private static func day(_ s: String, _ calendar: Calendar) -> Date? {
        let parts = s.split(whereSeparator: { "-/".contains($0) }).map { Int($0) }
        guard parts.count == 3, let y = parts[0], let m = parts[1], let d = parts[2], (1900...2200).contains(y), (1...12).contains(m), (1...31).contains(d) else { return nil }
        return calendar.date(from: DateComponents(year: y, month: m, day: d))
    }

    /// The start of the day a while ago: 3d, 2w, 6m or 1y.
    private static func ago(_ s: String, _ now: Date, _ calendar: Calendar) -> Date? {
        guard let unit = s.last, let n = Int(s.dropLast()), (0...10_000).contains(n) else { return nil }
        let units: [Character: (Calendar.Component, Int)] = ["d": (.day, 1), "w": (.day, 7), "m": (.month, 1), "y": (.year, 1)]
        guard let (component, factor) = units[unit] else { return nil }
        return calendar.date(byAdding: component, value: -n * factor, to: calendar.startOfDay(for: now))
    }

    /// Split at spaces, except inside quotes.
    private static func tokens(_ s: String) -> [(text: String, isQuoted: Bool)] {
        var out: [(String, Bool)] = [], current = "", inQuotes = false, startedQuoted = false
        func finish() {
            if !current.isEmpty { out.append((current, startedQuoted)) }
            current = ""; startedQuoted = false
        }
        for c in s {
            if "\"“”".contains(c) {
                if current.isEmpty, !inQuotes { startedQuoted = true }
                inQuotes.toggle()
            } else if c.isWhitespace, !inQuotes { finish() } else { current.append(c) }
        }
        finish()
        return out
    }

    // MARK: Matching

    /// - onServer: the server found it. It also looks in text that isn't on this Mac, so its word counts for what only the
    ///   whole message can tell. Everything else is known here.
    func matches(_ m: MessageRecord, onServer: Bool) -> Bool {
        terms.allSatisfy { t in
            if onServer, !t.isNegated {
                switch t.condition {
                case .text, .subject, .hasAttachment, .gmailOnly: return true
                default: break
                }
            }
            return Self.holds(t.condition, m) != t.isNegated
        }
    }

    private static func holds(_ c: Condition, _ m: MessageRecord) -> Bool {
        func contains(_ addresses: [Address], _ s: String) -> Bool { addresses.contains { "\($0.name) \($0.email)".lowercased().contains(s) } }
        switch c {
        case .text(let s): return m.subject.lowercased().contains(s) || m.snippet.lowercased().contains(s) || contains([m.from] + m.to + m.cc, s)
        case .from(let s): return contains([m.from], s)
        case .to(let s): return contains(m.to + m.cc, s)
        case .subject(let s): return m.subject.lowercased().contains(s)
        case .label("inbox"): return MailView.inbox.contains(m)   // not while it's snoozed
        case .label(let s): return m.labels.contains { names($0, s) }
        case .hasAttachment: return m.hasAttachments
        case .gmailOnly: return false
        case .unread: return !m.seen
        case .flagged: return m.flagged
        case .before(let d): return m.received < d
        case .since(let d): return m.received >= d
        }
    }

    /// As in Gmail, `label:my-label` also means "My label".
    private static func names(_ label: String, _ s: String) -> Bool {
        func plain(_ s: String) -> String { s.lowercased().replacingOccurrences(of: " ", with: "-") }
        let system = label.hasPrefix("\\") ? String(label.dropFirst()) : label
        return plain(system) == plain(s)
    }

    // MARK: Asking the server

    /// Whether a folder can hold matches. Where folders are labels, there's no other way to ask for one.
    func includesFolder(_ label: String) -> Bool {
        terms.allSatisfy { t in
            if case .label(let s) = t.condition { return Self.names(label, s) != t.isNegated }
            return true
        }
    }

    /// Gmail's own search language. Its dates can be exact times, which avoids any doubt about time zones.
    var gmail: String {
        func quoted(_ s: String) -> String {
            let clean = s.replacingOccurrences(of: "\"", with: " ").replacingOccurrences(of: "\\", with: " ")
            return clean.allSatisfy { $0.isLetter || $0.isNumber || "@._".contains($0) } ? clean : "\"\(clean)\""
        }
        return terms.map { t in
            (t.isNegated ? "-" : "") + { () -> String in
                switch t.condition {
                case .text(let s): quoted(s)
                case .from(let s): "from:\(quoted(s))"
                case .to(let s): "{to:\(quoted(s)) cc:\(quoted(s))}"
                case .subject(let s): "subject:\(quoted(s))"
                case .label(let s): ["inbox", "sent", "drafts"].contains(s) ? "in:\(s)" : "label:\(quoted(s))"
                case .gmailOnly(let name, let s): "\(name):\(quoted(s))"
                case .hasAttachment: "has:attachment"
                case .unread: "is:unread"
                case .flagged: "is:starred"
                case .before(let d): "before:\(Int(d.timeIntervalSince1970))"
                case .since(let d): "after:\(Int(d.timeIntervalSince1970) - 1)"
                }
            }()
        }.joined(separator: " ")
    }

    /// Criteria for other servers. A literal carries any characters. `matches` settles what they can only roughly tell.
    var imap: [IMAPClient.Part] {
        var parts: [IMAPClient.Part] = []
        func add(_ s: String) {
            if case .text(let before)? = parts.last { parts[parts.count - 1] = .text(before + s) } else { parts.append(.text(s)) }
        }
        func add(_ key: String, _ value: String) { add(key + " "); parts.append(.literal(Data(value.utf8))) }
        for t in terms {
            if !parts.isEmpty { add(" ") }
            let not = t.isNegated ? "NOT " : ""
            switch t.condition {
            case .text(let s), .gmailOnly(_, let s): add(not + "TEXT", s)
            case .from(let s): add(not + "FROM", s)
            case .to(let s): add(not + "OR TO", s); add(" CC", s)
            case .subject(let s): add(not + "SUBJECT", s)
            case .label: add("ALL")   // see includesFolder
            // The nearest thing there is. The other way round it would miss mail, so that's left to `matches`.
            case .hasAttachment: add(t.isNegated ? "ALL" : "HEADER Content-Type multipart/mixed")
            case .unread: add(t.isNegated ? "SEEN" : "UNSEEN")
            case .flagged: add(t.isNegated ? "UNFLAGGED" : "FLAGGED")
            // Servers compare days in a time zone of their own, so ask for a day more.
            case .before(let d): add("BEFORE \(MailDates.searchDay(d.addingTimeInterval(86_400 * 2)))")
            case .since(let d): add("SINCE \(MailDates.searchDay(d.addingTimeInterval(-86_400)))")
            }
        }
        return parts.isEmpty ? [.text("ALL")] : parts
    }
}
