import Foundation

/// A calendar event sent by mail (RFC 5545 and 5546).
public struct Invitation: Sendable {
    public enum Method: String, Sendable { case request = "REQUEST", cancel = "CANCEL", reply = "REPLY", publish = "PUBLISH" }
    public enum Response: String, Codable, Sendable, CaseIterable {
        case accepted = "ACCEPTED", tentative = "TENTATIVE", declined = "DECLINED"
        /// As calendars word it in the subject of a reply.
        var subject: String { switch self { case .accepted: "Accepted"; case .tentative: "Tentative"; case .declined: "Declined" } }
        var sentence: String {
            switch self { case .accepted: "has accepted this invitation"; case .tentative: "might attend"; case .declined: "has declined this invitation" }
        }
    }
    public struct Attendee: Hashable, Sendable {
        public var address: Address
        public var response: Response?
    }

    public var method: Method
    public var summary: String
    public var location: String
    public var start: Date
    /// When it's over. For whole days, the start of the last one.
    public var end: Date
    public var isAllDay: Bool
    public var repeats: Bool
    public var organizer: Address?
    public var attendees: [Attendee]
    /// The calendar data as it came.
    public var source: Data

    private var event: [Property]
    private var zones: [String]      // VTIMEZONE blocks, unchanged

    /// The first event in a message's attachments.
    public static func find(in attachments: [MIMEPart]) -> Invitation? {
        attachments.lazy.filter(isCalendar).compactMap { Invitation($0.text) }.first
    }

    public static func isCalendar(_ p: MIMEPart) -> Bool { ["text/calendar", "application/ics"].contains(p.type) }

    public init?(_ ics: String, timeZone: TimeZone = .current) {
        let lines = ics.replacingOccurrences(of: #"\r?\n[ \t]"#, with: "", options: .regularExpression)
            .split(whereSeparator: \.isNewline).map(String.init)
        var method: String?, events: [[Property]] = [], zones: [[String]] = [], open: [String] = []
        for line in lines {
            let p = Property(line)
            if p.name == "BEGIN" {
                open.append(p.value.uppercased())
                if open.last == "VEVENT" { events.append([]) }
                if open.last == "VTIMEZONE" { zones.append([]) }
            }
            if open.contains("VTIMEZONE"), !zones.isEmpty { zones[zones.count - 1].append(line) }
            if open == ["VCALENDAR"], p.name == "METHOD" { method = p.value.uppercased() }
            // Not what is in the event's alarms.
            if open.last == "VEVENT", p.name != "BEGIN", p.name != "END" { events[events.count - 1].append(p) }
            if p.name == "END" { _ = open.popLast() }
        }
        // A series can come with changed occurrences. The one without RECURRENCE-ID is the series itself.
        guard let event = events.first(where: { !$0.contains { $0.name == "RECURRENCE-ID" } }) ?? events.first else { return nil }
        func first(_ name: String) -> Property? { event.first { $0.name == name } }
        let observed = Dictionary(zones.compactMap(Zone.init).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        guard let from = first("DTSTART"), let start = Self.date(from, observed, timeZone) else { return nil }

        self.method = method.map { Method(rawValue: $0) ?? .publish } ?? .publish
        self.event = event
        self.zones = zones.map { $0.joined(separator: "\r\n") }
        self.start = start
        source = Data(ics.utf8)
        isAllDay = from.value.count == 8
        let length = first("DURATION").flatMap { Self.duration($0.value) }
        var end = first("DTEND").flatMap { Self.date($0, observed, timeZone) } ?? length.map { start.addingTimeInterval($0) } ?? start
        // The end isn't part of the event. An hour is taken off so that a change of the clocks can't matter.
        if isAllDay, end > start {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            end = calendar.startOfDay(for: end.addingTimeInterval(-3600))
        }
        self.end = max(start, end)
        summary = first("SUMMARY").map { Self.unescape($0.value) } ?? ""
        location = first("LOCATION").map { Self.unescape($0.value) } ?? ""
        repeats = event.contains { ["RRULE", "RDATE"].contains($0.name) }
        organizer = first("ORGANIZER").flatMap(Self.person)
        attendees = event.filter { $0.name == "ATTENDEE" }.compactMap { p in
            Self.person(p).map { Attendee(address: $0, response: p.parameters["PARTSTAT"].flatMap { Response(rawValue: $0.uppercased()) }) }
        }
    }

    // MARK: Replying

    /// Whether the organizer is waiting for an answer from one of these addresses.
    public func canReply(from own: Set<String>) -> Bool {
        guard method == .request, let o = organizer, o.isValid else { return false }
        return event.contains { $0.name == "UID" } && !own.contains(o.email.lowercased())
    }

    /// The mail that tells the organizer's calendar. `own` are all of the user's addresses, as the invitation may
    /// have gone to another one than the account's.
    public func reply(_ response: Response, from account: Address, own: Set<String>, date: Date = Date()) -> (data: Data, to: Address)? {
        guard canReply(from: own), let organizer else { return nil }
        let invited = attendees.first { $0.address.email.lowercased() == account.email.lowercased() }
            ?? attendees.first { own.contains($0.address.email.lowercased()) }
        let me = Address(name: account.name, email: invited?.address.email ?? account.email)

        var mail = OutgoingMessage(from: account)
        mail.to = [organizer]
        mail.subject = "\(response.subject): \(summary)"
        // The same headers as other mail, around a body of another kind.
        let headers = MIMEPart.parse(mail.encoded(date: date)).headers.filter { !$0.name.lowercased().hasPrefix("content-") }
        let text = "\(me.display) \(response.sentence): \(summary)\r\n"
        let ics = replyCalendar(response, me, date)
        let mixed = "expiry-\(UUID().uuidString)", alternative = "expiry-\(UUID().uuidString)"
        func part(_ type: String, _ s: String, _ more: String = "") -> String {
            "Content-Type: \(type)\r\nContent-Transfer-Encoding: base64\r\n\(more)\r\n"
                + Data(s.utf8).base64EncodedString(options: [.lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed]) + "\r\n"
        }
        // Some calendars look for the answer in the body, others for a file.
        let body = """
        Content-Type: multipart/mixed; boundary="\(mixed)"\r
        \r
        --\(mixed)\r
        Content-Type: multipart/alternative; boundary="\(alternative)"\r
        \r
        --\(alternative)\r
        \(part("text/plain; charset=utf-8", text))--\(alternative)\r
        \(part("text/calendar; charset=utf-8; method=REPLY", ics))--\(alternative)--\r
        --\(mixed)\r
        \(part("application/ics; name=\"invite.ics\"", ics, "Content-Disposition: attachment; filename=\"invite.ics\"\r\n"))--\(mixed)--\r

        """
        return (Data((headers.map { "\($0.name): \($0.value)\r\n" }.joined() + body).utf8), organizer)
    }

    func replyCalendar(_ response: Response, _ me: Address, _ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        var lines = ["BEGIN:VCALENDAR", "PRODID:-//Expiry//Expiry//EN", "VERSION:2.0", "METHOD:REPLY"]
        lines += zones.flatMap { $0.components(separatedBy: "\r\n") }
        lines += ["BEGIN:VEVENT", "DTSTAMP:\(f.string(from: date))"]
        // What tells the organizer's calendar which event, and which version of it, this is about.
        for name in ["UID", "SEQUENCE", "RECURRENCE-ID", "ORGANIZER", "DTSTART", "DTEND", "DURATION", "SUMMARY"] {
            if let p = event.first(where: { $0.name == name }) { lines.append(p.line) }
        }
        let name = me.name.filter { $0 != "\"" && !$0.isNewline }
        lines.append("ATTENDEE;PARTSTAT=\(response.rawValue)" + (name.isEmpty ? "" : ";CN=\"\(name)\"") + ":mailto:\(me.email)")
        lines += ["END:VEVENT", "END:VCALENDAR"]
        return lines.map(Self.fold).joined(separator: "\r\n") + "\r\n"
    }

    /// Lines may be 75 bytes long, and mustn't be cut inside a character.
    static func fold(_ line: String) -> String {
        var out = "", length = 0
        for c in line {
            let n = String(c).utf8.count
            if length + n > 74 { out += "\r\n "; length = 1 }
            out.append(c)
            length += n
        }
        return out
    }

    // MARK: Reading

    struct Property: Sendable {
        var name: String, parameters: [String: String] = [:], value: String, line: String

        /// `NAME;PARAMETER="a:b":value`
        init(_ line: String) {
            self.line = line
            var fields: [String] = [], current = "", quoted = false, rest: String?
            for i in line.indices {
                let c = line[i]
                if c == "\"" { quoted.toggle(); continue }
                if !quoted, c == ":" { rest = String(line[line.index(after: i)...]); break }
                if !quoted, c == ";" { fields.append(current); current = "" } else { current.append(c) }
            }
            fields.append(current)
            name = fields[0].uppercased()
            value = rest ?? ""
            for f in fields.dropFirst() {
                let pair = f.split(separator: "=", maxSplits: 1).map(String.init)
                if pair.count == 2 { parameters[pair[0].uppercased()] = pair[1] }
            }
        }
    }

    private static func person(_ p: Property) -> Address? {
        guard p.value.lowercased().hasPrefix("mailto:") else { return nil }
        let email = String(p.value.dropFirst(7)).trimmingCharacters(in: .whitespaces)
        let name = p.parameters["CN"] ?? ""
        return email.isEmpty ? nil : Address(name: name.lowercased() == email.lowercased() ? "" : name, email: email)
    }

    static func unescape(_ s: String) -> String {
        var out = "", escaped = false
        for c in s {
            if escaped { out.append(c == "n" || c == "N" ? "\n" : c); escaped = false }
            else if c == "\\" { escaped = true } else { out.append(c) }
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// P1D, PT1H30M, P1W
    static func duration(_ s: String) -> TimeInterval? {
        guard s.hasPrefix("P") || s.hasPrefix("+P") else { return nil }
        let units: [Character: Double] = ["W": 604_800, "D": 86_400, "H": 3600, "M": 60, "S": 1]
        var total = 0.0, digits = ""
        for c in s {
            if c.isNumber { digits.append(c) } else if let unit = units[c], let n = Double(digits) { total += n * unit; digits = "" }
        }
        return total
    }

    private static func components(_ s: String) -> DateComponents? {
        let d = s.filter(\.isNumber).compactMap(\.wholeNumberValue)
        guard d.count == 8 || d.count == 14 else { return nil }
        func n(_ r: Range<Int>) -> Int { d[r].reduce(0) { $0 * 10 + $1 } }
        var c = DateComponents(year: n(0..<4), month: n(4..<6), day: n(6..<8))
        if d.count == 14 { c.hour = n(8..<10); c.minute = n(10..<12); c.second = n(12..<14) }
        return c
    }

    private static func date(_ p: Property, _ zones: [String: Zone], _ local: TimeZone) -> Date? {
        guard let c = components(p.value) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = local
        guard c.hour != nil else { return calendar.date(from: c) }
        var offset: Int?
        if p.value.hasSuffix("Z") {
            calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        } else if let id = p.parameters["TZID"] {
            // Outlook's names for time zones mean nothing here, but it describes them in the file.
            if id.contains("/"), let zone = TimeZone(identifier: id) { calendar.timeZone = zone }
            else if let zone = zones[id] { offset = zone.offset(at: c); calendar.timeZone = TimeZone(secondsFromGMT: 0)! }
            else if let zone = TimeZone(identifier: id) { calendar.timeZone = zone }
        }
        return calendar.date(from: c)?.addingTimeInterval(-Double(offset ?? 0))
    }

    /// A time zone as described by VTIMEZONE: since when, and from which day of each year, which offset applies.
    private struct Zone {
        struct Rule { var start: DateComponents; var offset: Int; var month: Int?; var week: Int?; var weekday: Int? }
        var id = ""
        var rules: [Rule] = []

        init?(_ lines: [String]) {
            var rule: Rule?
            for p in lines.map(Property.init) {
                switch p.name {
                case "TZID": id = p.value
                case "BEGIN" where p.value.uppercased() != "VTIMEZONE": rule = Rule(start: DateComponents(), offset: 0)
                case "END": if let r = rule, r.start.year != nil { rules.append(r) }; rule = nil
                case "DTSTART": if let c = Invitation.components(p.value) { rule?.start = c }
                case "TZOFFSETTO":
                    let digits = p.value.filter(\.isNumber).compactMap(\.wholeNumberValue)
                    if digits.count >= 4 { rule?.offset = (p.value.hasPrefix("-") ? -1 : 1) * ((digits[0] * 10 + digits[1]) * 3600 + (digits[2] * 10 + digits[3]) * 60) }
                case "RRULE":
                    for part in p.value.uppercased().split(separator: ";") {
                        let pair = part.split(separator: "=").map(String.init)
                        guard pair.count == 2 else { continue }
                        if pair[0] == "BYMONTH" { rule?.month = Int(pair[1]) }
                        if pair[0] == "BYDAY" {   // 2SU: the second Sunday; -1SU: the last
                            rule?.weekday = ["SU", "MO", "TU", "WE", "TH", "FR", "SA"].firstIndex(of: String(pair[1].suffix(2))).map { $0 + 1 }
                            rule?.week = Int(pair[1].dropLast(2))
                        }
                    }
                default: break
                }
            }
            if id.isEmpty || rules.isEmpty { return nil }
        }

        func offset(at c: DateComponents) -> Int {
            // Wall-clock times are compared as if they were all in GMT.
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(secondsFromGMT: 0)!
            guard let year = c.year, let when = calendar.date(from: c) else { return rules[0].offset }
            var last: (date: Date, offset: Int)?
            for r in rules {
                var starts = [calendar.date(from: r.start)]
                if let month = r.month, let week = r.week, let weekday = r.weekday {
                    for y in [year - 1, year] where y >= r.start.year ?? 0 {
                        // The first such weekday of the month, or for a negative week, of the next one. Then so many weeks on or back.
                        guard let first = calendar.date(from: DateComponents(year: y, month: week < 0 ? month + 1 : month, day: 1, hour: r.start.hour, minute: r.start.minute))
                        else { continue }
                        let days = (weekday - calendar.component(.weekday, from: first) + 7) % 7 + (week < 0 ? week : week - 1) * 7
                        starts.append(first.addingTimeInterval(Double(days) * 86_400))
                    }
                }
                for case let s? in starts where s <= when && s > last?.date ?? .distantPast { last = (s, r.offset) }
            }
            return last?.offset ?? rules[0].offset
        }
    }
}
