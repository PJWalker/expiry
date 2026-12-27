import Foundation

/// What the built-in rules made of a message.
public enum Verdict: Sendable {
    case decided(Assessment)
    /// No rule is sure. The model decides, helped by these facts.
    case deferred(facts: [String])
}

/// Built-in rules that run after the user's own and before the model.
///
/// They are meant to be right rather than thorough. A wrong "keep" costs a click, but a wrong
/// expiry can hide something that mattered, so anything doubtful is left to the model:
/// - an expiry needs positive evidence (a date, a code, a parcel), never just "it's a newsletter";
/// - reasons to keep are looked at before reasons to expire;
/// - a date that doesn't add up (wrong weekday, day and month unclear) counts as doubt.
public struct BuiltInRules {
    let m: MessageRecord
    let subject: String
    let text: String
    /// Sent by a program: says so in its headers, or comes from a no-reply address.
    let isAutomatic: Bool
    /// Sent to a list: newsletters, marketing, but also many notices.
    let isBulk: Bool
    let dates: FoundDates
    let subjectDates: FoundDates
    let calendarDay: Date?
    let calendar: Calendar

    /// - part: the parsed message, if it has been downloaded.
    public init(_ m: MessageRecord, part: MIMEPart?, calendar: Calendar = .current) {
        self.m = m
        self.calendar = calendar
        subject = Self.clean(m.subject)
        text = Self.clean(part.map(Self.readable) ?? m.snippet, limit: 6000)

        func header(_ name: String) -> String? { part?.header(name)?.trimmingCharacters(in: .whitespaces).lowercased() }
        let auto = header("Auto-Submitted").map { !$0.hasPrefix("no") } ?? false
        let local = m.from.email.split(separator: "@").first.map(String.init) ?? ""
        isAutomatic = auto || header("X-Auto-Response-Suppress") != nil
            || local.has(#"(^|[._+-])(no|do[._-]?not)[._-]?reply|^(mailer-daemon|postmaster|notifications?|alerts?|receipts?)\b"#)
        isBulk = header("List-Unsubscribe") != nil || header("List-Id") != nil
            || ["bulk", "list", "junk"].contains(header("Precedence") ?? "")

        subjectDates = FoundDates(in: subject, received: m.received, calendar: calendar, relative: true)
        dates = FoundDates(in: subject + "\n" + text, received: m.received, calendar: calendar)
        calendarDay = part.flatMap { CalendarInvite.lastDay(in: $0, calendar: calendar) }
    }

    /// - inOwnConversation: the user has written in this conversation.
    /// - isCorrespondent: the user has written to this sender before.
    public func judge(inOwnConversation: Bool = false, isCorrespondent: Bool = false) -> Verdict {
        func keep(_ reason: String) -> Verdict { .decided(Assessment(category: .needsAttention, reason: reason)) }
        func fleeting(_ reason: String) -> Verdict { .decided(Assessment(category: .fleeting, reason: reason)) }
        func until(_ day: Date, _ reason: String) -> Verdict { .decided(Assessment(category: .dated, until: day, reason: reason)) }
        let today = calendar.startOfDay(for: m.received)

        // People.
        if !isAutomatic {
            if inOwnConversation { return keep("You've written in this conversation.") }
            if isCorrespondent, !isBulk { return keep("From someone you've written to.") }
        }

        // Money. A payment that takes care of itself is only news until it has happened.
        let isOffer = isBulk && subject.has(Pattern.offer)
        if !isOffer, subject.has(Pattern.payment) {
            if !subject.has(Pattern.problem), let day = dates.latest(near: Pattern.automaticPayment, after: today) {
                return until(day, "Notice of an automatic payment.")
            }
            if text.has(Pattern.due) || subject.has(Pattern.due), text.has(Pattern.amount), !text.has(Pattern.settled), !text.has(Pattern.automaticPayment) {
                return keep("A payment is due.")
            }
        }

        // Things that happen on a day.
        if let calendarDay, calendarDay >= today { return until(calendarDay, "Has a calendar event.") }
        let isBooking = subject.has(Pattern.booking) && !subject.has(Pattern.supportTicket)
            || subject.has(Pattern.confirmed) && text.has(Pattern.addToCalendar)
        if isBooking, !isOffer, !dates.isDoubtful {
            if let day = dates.latest(after: today) ?? subjectDates.latest(after: today) { return until(day, "A booking or appointment.") }
            // Dates of today are usually the order date, so they only count in the subject.
            if subjectDates.days.contains(today) { return until(today, "A booking or appointment.") }
        }

        // Things only the user can sort out.
        if !isOffer, subject.has(Pattern.problem) { return keep("Asks you to do something.") }
        if subject.has(Pattern.security) { return keep("A change to an account's security.") }

        // From here on a message can expire within a day, so a document is a reason to stop.
        if !m.hasAttachments {
            if !isBooking, hasCode { return fleeting("A one-time code.") }
            if hasShortLivedLink { return fleeting("A link that works for a short time.") }
            if subject.has(Pattern.parcel), !subject.has(Pattern.parcelTrouble) { return fleeting("A delivery update.") }
            if isAutomatic || isBulk, subject.has(Pattern.feedback) { return fleeting("Asks for a review or feedback.") }
            if isAutomatic || isBulk, subject.has(Pattern.live) { return fleeting("Something that is live now.") }
        }
        if isBulk, !subject.has(Pattern.duty), !subjectDates.isDoubtful {
            if let day = subjectDates.latest(from: today) { return until(day, "An event or offer with a date.") }
            if isOffer, !m.hasAttachments { return fleeting("A sales offer.") }
        }
        return .deferred(facts: facts)
    }

    private var hasCode: Bool {
        text.count < 2500 && (subject + "\n" + text.prefix(600)).has(Pattern.code) && text.has(#"(?<![\d.,$£€#/-])(\d{4,8}|\d{3}[ -]\d{3})(?![\d/-]|[.,]\d)"#)
    }
    private var hasShortLivedLink: Bool { subject.has(Pattern.link) && text.has(Pattern.shortLived) }

    /// Fleeting, but the user is probably waiting for it right now.
    public var isSignInHelp: Bool { hasCode || hasShortLivedLink }

    private var facts: [String] {
        var f: [String] = []
        if isBulk { f.append("It was sent to a mailing list.") } else if isAutomatic { f.append("It was sent automatically.") }
        if m.hasAttachments { f.append("It has an attached document.") }
        let coming = dates.days.filter { $0 >= calendar.startOfDay(for: m.received) }.sorted()
        if !coming.isEmpty, !dates.isDoubtful {
            f.append("Dates it mentions: " + coming.prefix(5).map { d in
                let c = calendar.dateComponents([.year, .month, .day], from: d)
                return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
            }.joined(separator: ", ") + ".")
        }
        return f
    }

    // MARK: Text

    /// Some newsletters have a plain part that only says "view this in a browser", so prefer the longer one.
    private static func readable(_ part: MIMEPart) -> String {
        let c = part.content
        let plain = c.plain ?? "", html = c.html.map(PlainText.fromHTML) ?? ""
        return withoutLinks(html).count > withoutLinks(plain).count ? html : plain
    }

    private static func withoutLinks(_ s: String) -> String {
        s.replacingOccurrences(of: #"https?://[^\s)>\]]+"#, with: " ", options: .regularExpression)
    }

    static func clean(_ s: String, limit: Int = 500) -> String {
        let visible = withoutLinks(String(s.prefix(60_000)))
            .replacingOccurrences(of: #"[\x{200B}-\x{200D}\x{034F}\x{00AD}\x{FEFF}]+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: #"[\s*_|]+"#, with: " ", options: .regularExpression)
        return String(visible.trimmingCharacters(in: .whitespaces).prefix(limit))
    }
}

/// The words the rules look for. All ignore case; "subject" ones are only tried on the subject.
private enum Pattern {
    // Subject.
    static let payment = #"\b(invoice|bill|billing|payment|repayment|direct debit|subscription|membership|plan|rent|renew(s|al|ing)?)\b"#
    static let booking = #"\b(booking|booked|appointments?|reservations?|e-?tickets?|tickets?|itinerary|check-?in|your (flight|stay|trip))\b"#
    static let supportTicket = #"\btickets? ?(#|id|no\b|number)|\b(support|case|helpdesk)\b|\[[^\]]*ticket"#
    static let confirmed = #"\b(confirm(ed|ation)|you're (going|in|registered)|registration|order)\b"#
    static let problem = #"\baction (is |may be )?(required|needed)|\brequires? your (attention|action|consent|signature|approval)|\bproblem (billing|with your)|\b(payment|transaction|debit|charge) (was |has |is |has been )?(failed|declined|unsuccessful|overdue)|\b(failed|missed|declined|overdue) (payment|delivery)|\b(couldn't|could not|can't|unable to) (process|deliver|charge|take)|\boverdue\b|\bfinal notice\b|\bplease (sign|complete)\b"#
    static let security = #"\bsecurity alert\b|\b(new|unusual|suspicious|unrecogni[sz]ed) (sign-?in|log-?in|device|activity)\b|\bpassword (was |has been )?changed\b|\b(access token|ssh key|passkey|oauth app(lication)?|recovery (email|phone)|two-factor authentication|2fa)\b.{0,40}\b(added|created|removed|changed|disabled|turned off)\b|\bsign-?in (attempt )?(was )?blocked\b"#
    static let link = #"\b(password reset|reset your .{0,30}password|(confirm|verify) your e-?mail|e-?mail verification|(magic|sign-?in|log-?in) link)\b"#
    static let parcel = #"\bout for delivery\b|\b(package|parcel|order|shipment|delivery|item)s?\b.*\b(delivered|arriv(es|ing) today|shipping status|being prepared)\b|^delivered:"#
    static let parcelTrouble = #"\b(attempt|missed|unable|couldn't|could not|not|failed|delayed|ready|collect|collection|pick-?up|return)\b"#
    static let feedback = #"\b(share|leave|give)\b.{0,20}\b(feedback|review)\b|\brate your\b|\brating reminder\b|\bwaiting for your review\b|\bhow (did we do|was your)\b|\b(like|want|love|value) your feedback\b"#
    static let live = #"\b(is|are|going|we're) live now\b|\blive video with\b.*\bnow\b|\bstarting now\b"#
    static let offer = #"\d ?% off\b|\bsale\b(?! (agreement|contract|of))|\bprice (drop|alert)\b|\b(black friday|cyber monday|boxing day)\b|\blimited[- ]time\b|\bfree shipping\b|\bdeals\b|\bdiscount\b|\bpromo code\b|\bselling out\b|\bsave (up to )?[$£€]?\d|\bclearance\b|\b(special|exclusive|latest) offers?\b|\byour\b.{0,40}\bcart\b"#
    /// A date next to one of these is a deadline or a change, not an event that passes.
    static let duty = #"\b(due|expir\w+|renew\w*|invoice|bill|billing|payment|repayment|statement|tax|lodge\w*|deadline|terminat\w+|suspen\w+|terms|policy|changes?|domain|licen[cs]e|vote|voting|election|account|appl(y|ications?))\b"#

    // Body.
    static let due = #"\bdue (date|on|by|today|tomorrow|now|in \d|\d|jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)|\b(amount|total|balance|payment|repayment) (is )?due\b|\bis due\b|\b(pay|payment|payable) by\b"#
    static let amount = #"([$£€]|\b(aud|usd|eur|gbp|nzd|cad)) ?(?!0+([.,]0+)?\b)\d"#
    static let settled = #"[$£€] ?0([.,]00)? due|\b(amount|total|balance) due:? ?\w{0,3}[$£€]? ?0([.,]00)?\b(?![.,]?\d)|\bno payment (is )?(required|due|needed)|\b(thanks|thank you) for your (payment|purchase)|\b(amount|date) paid\b|\bpaid in full\b"#
    static let automaticPayment = #"\b(will|to) (be |automatically )*(deducted|debited|charged|renew|charge|debit)\b|\b(automatically |plan |subscription |membership )renews\b"#
    static let addToCalendar = #"\badd to (your |my )?(\w+ )?(calendar|wallet)\b"#
    /// Not "confirmation code" or "access code", which are often for a booking.
    static let code = #"\b(verification|security|log-?in|sign-?in|one-?time|authentication|authori[sz]ation) (code|token|passcode|password)\b|\bone-?time (code|pin)\b|\botp\b|\bpasscode\b"#
    static let shortLived = #"\b(expires?|valid|works?)\b.{0,20}\b((\d|1\d|2[0-4]|an?|one|two|three|a few) hours?|(\d+|a few|five|ten|fifteen|thirty) min(ute)?s?)\b"#
}

extension String {
    func has(_ pattern: String) -> Bool { range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
}

/// Calendar days written out in a message.
struct FoundDates {
    struct Found { var day: Date; var range: NSRange; var hasTime: Bool }
    private(set) var found: [Found] = []
    /// A date was seen that can't be right, or can be read two ways.
    private(set) var isDoubtful = false
    private let source: String
    private let horizon: Date

    var days: Set<Date> { Set(found.map(\.day)) }

    private static let month = "(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)\\b"
    private static let weekday = "(?:\\b(sun|mon|tue|wed|thu|fri|sat)(?:day|s|sday|nesday|rs|rsday|urday)?\\.?,? +(?:the +)?)?"
    private static let year = "(?:,? +(20\\d{2})\\b)?"
    private static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
    private static let weekdays = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]
    private static func regex(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: .caseInsensitive) }
    // Weekday, day, last day of a range, month, year.
    private static let dayFirst = regex(weekday + "(?<![\\d:./$-])(\\d{1,2})(?:st|nd|rd|th)?(?: ?(?:-|–|to|and|&) ?(\\d{1,2})(?:st|nd|rd|th)?)? +(?:of +)?" + month + "\\.?" + year)
    // Weekday, month, day, last day of a range, year.
    private static let monthFirst = regex(weekday + "\\b" + month + "\\.? +(\\d{1,2})(?:st|nd|rd|th)?(?![\\d:.]\\d|\\d)(?: ?(?:-|–) ?(\\d{1,2})(?:st|nd|rd|th)?(?![\\d:]))?" + year)
    private static let iso = regex("(?<!\\d)(20\\d{2})-(\\d{2})-(\\d{2})(?!\\d)")
    private static let slashes = regex(weekday + "(?<![\\d/])(\\d{1,2})/(\\d{1,2})/(20\\d{2}|\\d{2})(?![\\d/])")
    private static let time = regex("\\b\\d{1,2}(?:[:.]\\d{2})? ?[ap]\\.?m\\b|\\b\\d{1,2}:\\d{2}\\b")

    /// - relative: also understand "ends tonight", "is tomorrow" and the like.
    init(in text: String, received: Date, calendar: Calendar, relative: Bool = false) {
        source = text
        let today = calendar.startOfDay(for: received)
        horizon = calendar.date(byAdding: .day, value: 400, to: today)!
        let rest = NSMutableString(string: text)
        var hits: [(day: Date, range: NSRange)] = []

        func each(_ r: NSRegularExpression, _ body: ([String?], NSRange) -> Void) {
            for match in r.matches(in: rest as String, range: NSRange(location: 0, length: rest.length)) {
                body((0..<match.numberOfRanges).map { match.range(at: $0).location == NSNotFound ? nil : rest.substring(with: match.range(at: $0)) }, match.range)
                // So that "25 December 14:00" isn't read again as "December 14". Same length, so ranges stay right.
                rest.replaceCharacters(in: match.range, with: String(repeating: "\u{1}", count: match.range.length))
            }
        }
        func date(_ y: Int, _ mo: Int, _ d: Int) -> Date? {
            guard (1...12).contains(mo), (1...31).contains(d), let day = calendar.date(from: DateComponents(year: y, month: mo, day: d)) else { return nil }
            return calendar.component(.day, from: day) == d ? day : nil   // no 31 February
        }
        func agrees(_ day: Date, _ weekday: String?) -> Bool {
            guard let weekday else { return true }
            return Self.weekdays[calendar.component(.weekday, from: day) - 1] == weekday.lowercased().prefix(3)
        }
        func add(weekday: String?, day: String?, last: String?, month: String?, year: String?, _ range: NSRange) {
            guard let month, month != "may", let mo = Self.months.firstIndex(of: String(month.lowercased().prefix(3))),
                  let first = day.flatMap({ Int($0) }) else { return }
            let end = last.flatMap { Int($0) }.flatMap { $0 > first ? $0 : nil } ?? first
            let y = calendar.component(.year, from: received)
            // Without a year it's the coming one, unless it was only just.
            let earliest = calendar.date(byAdding: .day, value: -60, to: today)!
            let start = year.flatMap { Int($0) }.map { date($0, mo + 1, first) }
                ?? [y - 1, y, y + 1].compactMap { date($0, mo + 1, first) }.first { $0 >= earliest }
            guard let start, agrees(start, weekday),
                  let result = date(calendar.component(.year, from: start), mo + 1, end) else { isDoubtful = true; return }
            hits.append((result, range))
        }

        each(Self.dayFirst) { g, r in add(weekday: g[1], day: g[2], last: g[3], month: g[4], year: g[5], r) }
        each(Self.monthFirst) { g, r in add(weekday: g[1], day: g[3], last: g[4], month: g[2], year: g[5], r) }
        each(Self.iso) { g, r in
            if let d = date(Int(g[1]!)!, Int(g[2]!)!, Int(g[3]!)!) { hits.append((d, r)) }
        }
        each(Self.slashes) { g, r in
            let a = Int(g[2]!)!, b = Int(g[3]!)!, y = Int(g[4]!)! % 100 + 2000
            let readings = Set([date(y, b, a), date(y, a, b)].compactMap { $0 }.filter { agrees($0, g[1]) })
            // 05/08/26 is two different days, depending on the country, unless a weekday settles it.
            if readings.count == 1 { hits.append((readings.first!, r)) } else { isDoubtful = true }
        }
        // Not just any "today": "try our new tool today" says nothing about when the message is stale.
        if relative {
            let before = #"\b(ends?|ending|closes|closing|until|is|it's|for|due) (today|tonight|tomorrow)\b"#
            if text.has(before + #"|\btoday only\b"#) {
                let days = text.has(#"\btomorrow\b"#) ? 1 : 0
                hits.append((calendar.date(byAdding: .day, value: days, to: today)!, NSRange(location: 0, length: 0)))
            }
        }

        found = hits.map { hit in
            let from = max(0, hit.range.location - 25), to = min(rest.length, NSMaxRange(hit.range) + 25)
            let around = NSRange(location: from, length: to - from)
            return Found(day: hit.day, range: hit.range, hasTime: Self.time.firstMatch(in: text, range: around) != nil)
        }
    }

    /// The last day after `day`, within about a year. Days given with a time win, because those
    /// are when something happens. Of several, the last is the safest.
    func latest(after day: Date) -> Date? { latest { $0 > day } }
    func latest(from day: Date) -> Date? { latest { $0 >= day } }

    private func latest(_ isWanted: (Date) -> Bool) -> Date? {
        let candidates = found.filter { isWanted($0.day) && $0.day <= horizon }
        return candidates.filter(\.hasTime).map(\.day).max() ?? candidates.map(\.day).max()
    }

    /// A date close after a phrase, e.g. "will be debited on 5 March".
    func latest(near pattern: String, after day: Date) -> Date? {
        guard !isDoubtful else { return nil }
        let s = source as NSString
        guard let r = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return nil }
        let phrases = r.matches(in: source, range: NSRange(location: 0, length: s.length)).map(\.range)
        return found.filter { f in
            f.day > day && phrases.contains { f.range.location >= $0.location && f.range.location - NSMaxRange($0) < 60 }
        }.map(\.day).max()
    }
}

/// Reads the last day of an attached calendar event (RFC 5545). Nothing for events that repeat.
enum CalendarInvite {
    static func lastDay(in part: MIMEPart, calendar: Calendar) -> Date? {
        guard let ics = find(part) else { return nil }
        let lines = ics.replacingOccurrences(of: #"\r?\n[ \t]"#, with: "", options: .regularExpression)
            .split(whereSeparator: \.isNewline).map(String.init)
        var inEvent = false, start: Date?, end: Date?, last: Date?
        for line in lines {
            let name = line.prefix { $0 != ":" && $0 != ";" }.uppercased()
            switch name {
            case "BEGIN" where line.uppercased().hasSuffix("VEVENT"): inEvent = true; start = nil; end = nil
            case "END" where line.uppercased().hasSuffix("VEVENT"):
                guard let day = end ?? start else { return nil }
                last = max(last ?? day, day)
                inEvent = false
            case "RRULE" where inEvent, "RDATE" where inEvent: return nil   // happens again
            case "DTSTART" where inEvent: start = day(line, calendar)
            case "DTEND" where inEvent: end = day(line, calendar, isEnd: true)
            default: break
            }
        }
        return last
    }

    private static func find(_ part: MIMEPart) -> String? {
        if part.type == "text/calendar" || part.type == "application/ics" { return part.text }
        return part.children.lazy.compactMap(find).first
    }

    private static func day(_ line: String, _ calendar: Calendar, isEnd: Bool = false) -> Date? {
        guard let value = line.split(separator: ":").last, value.count >= 8 else { return nil }
        let digits = value.filter(\.isNumber).compactMap(\.wholeNumberValue)
        guard digits.count >= 8 else { return nil }
        func number(_ r: Range<Int>) -> Int { digits[r].reduce(0) { $0 * 10 + $1 } }
        var c = DateComponents(year: number(0..<4), month: number(4..<6), day: number(6..<8))
        var zoned = calendar
        if digits.count >= 12 {
            c.hour = number(8..<10); c.minute = number(10..<12)
            if value.hasSuffix("Z") { zoned.timeZone = TimeZone(secondsFromGMT: 0)! }
        }
        guard var date = zoned.date(from: c) else { return nil }
        // The end is exclusive: an event that ends at midnight, or an all-day one, was over the day before.
        if isEnd { date.addTimeInterval(-1) }
        return calendar.startOfDay(for: date)
    }
}
