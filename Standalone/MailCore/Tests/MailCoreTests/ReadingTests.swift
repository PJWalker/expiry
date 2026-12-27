import WebKit
import XCTest
@testable import MailCore

final class SearchQueryTests: XCTestCase {
    private let calendar: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Australia/Sydney")!; return c }()
    private func day(_ m: Int, _ d: Int, _ h: Int = 0) -> Date { calendar.date(from: DateComponents(year: 2026, month: m, day: d, hour: h))! }
    private func query(_ s: String) -> SearchQuery { SearchQuery(s, now: day(12, 27, 15), calendar: calendar) }

    private var mail: MessageRecord {
        var m = MessageRecord(accountID: "a", mailbox: "INBOX", uid: 1, messageID: "1@x", from: Address(name: "Maya Chen", email: "maya@example.org"),
                              subject: "Dinner on Saturday?", received: day(12, 20, 9), labels: [Label.inbox, "Close Family"])
        m.to = [Address(name: "Sam", email: "sam@example.com")]
        m.cc = [Address(email: "alex@example.com")]
        m.snippet = "The new place by the river"
        return m
    }

    private func finds(_ s: String, onServer: Bool = false) -> Bool { query(s).matches(mail, onServer: onServer) }

    func testFilters() {
        for hit in ["dinner river", "maya", "alex", "from:maya", "FROM:Chen", "from:\"maya chen\"", "to:sam", "to:alex", "subject:dinner", "-from:priya", "is:unread",
                    "-is:read", "-is:flagged", "-has:attachment", "label:close-family", "in:inbox", "before:2026-12-21", "after:2026/12/20", "-after:2026-12-21",
                    "newer_than:7d", "older_than:6d", "\"place by\"", "“place by”", "from:maya subject:dinner river"] {
            XCTAssertTrue(finds(hit), hit)
        }
        for miss in ["from:sam", "to:maya", "subject:river", "is:read", "is:flagged", "has:attachment", "-dinner", "label:family", "before:2026-12-20", "after:2026-12-21",
                     "newer_than:6d", "older_than:7d", "\"by place\"", "\"from:maya\"", "from:maya lunch", "filename:pdf"] {
            XCTAssertFalse(finds(miss), miss)
        }
    }

    func testUnfinishedFiltersAreIgnored() {
        for s in ["from:", "has:att", "is:un", "before:2026-1", "-is:", "  "] { XCTAssertTrue(query(s).isEmpty, s) }
        XCTAssertFalse(query("re: hello").isEmpty)
        XCTAssertFalse(query("https://example.org").isEmpty)
    }

    func testWhatTheServerFoundCountsForText() {
        XCTAssertTrue(finds("needle", onServer: true))
        XCTAssertTrue(finds("has:attachment", onServer: true))
        XCTAssertFalse(finds("needle from:sam", onServer: true))
        XCTAssertFalse(finds("needle is:read", onServer: true))
    }

    func testGmail() {
        XCTAssertEqual(query("from:\"Maya Chen\" -is:read has:attachment river filename:pdf").gmail, "from:\"maya chen\" is:unread has:attachment river filename:pdf")
        XCTAssertEqual(query("-label:Close-Family is:flagged -word").gmail, "-label:\"close-family\" is:starred -word")
        XCTAssertEqual(query("before:2026-12-21").gmail, "before:\(Int(day(12, 21).timeIntervalSince1970))")
        XCTAssertEqual(query("quo\\te").gmail, "\"quo te\"")
    }

    func testIMAP() {
        func sent(_ s: String) -> String {
            query(s).imap.map { part in
                switch part {
                case .text(let t): t
                case .literal(let d): "{\(String(decoding: d, as: UTF8.self))}"
                }
            }.joined()
        }
        XCTAssertEqual(sent("from:maya -river is:unread"), "FROM {maya} NOT TEXT {river} UNSEEN")
        XCTAssertEqual(sent("to:sam subject:dinner"), "OR TO {sam} CC {sam} SUBJECT {dinner}")
        XCTAssertEqual(sent("-to:sam"), "NOT OR TO {sam} CC {sam}")
        XCTAssertEqual(sent("after:2026-12-20 before:2026-12-21"), "SINCE 18-Dec-2026 BEFORE 22-Dec-2026")
        XCTAssertEqual(sent(""), "ALL")
        XCTAssertTrue(query("in:clients").includesFolder("Clients"))
        XCTAssertFalse(query("in:clients").includesFolder(Label.inbox))
    }
}

final class InvitationTests: XCTestCase {
    private let ics = """
    BEGIN:VCALENDAR\r
    METHOD:REQUEST\r
    BEGIN:VTIMEZONE\r
    TZID:Made Up Standard Time\r
    BEGIN:STANDARD\r
    DTSTART:16010101T030000\r
    TZOFFSETFROM:+1100\r
    TZOFFSETTO:+1000\r
    RRULE:FREQ=YEARLY;BYDAY=1SU;BYMONTH=4\r
    END:STANDARD\r
    BEGIN:DAYLIGHT\r
    DTSTART:16010101T020000\r
    TZOFFSETFROM:+1000\r
    TZOFFSETTO:+1100\r
    RRULE:FREQ=YEARLY;BYDAY=1SU;BYMONTH=10\r
    END:DAYLIGHT\r
    END:VTIMEZONE\r
    BEGIN:VEVENT\r
    UID:event-1\r
    SEQUENCE:2\r
    ORGANIZER;CN="Nair, Priya":mailto:priya@work.example\r
    ATTENDEE;CN=Sam;PARTSTAT=NEEDS-ACTION:mailto:Sam@work.example\r
    ATTENDEE;PARTSTAT=ACCEPTED:mailto:alex@work.example\r
    DTSTART;TZID=Made Up Standard Time:20270105T100000\r
    DTEND;TZID=Made Up Standard Time:20270105T110000\r
    SUMMARY:Contract review\\, part 2: the lo\r
     ng one\r
    LOCATION:Room 4\\nSecond floor\r
    BEGIN:VALARM\r
    SUMMARY:Alarm\r
    TRIGGER:-PT15M\r
    END:VALARM\r
    END:VEVENT\r
    END:VCALENDAR\r

    """
    private func utc(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }
    private let sam = Address(name: "Sam Rivera", email: "sam@work.example")

    func testReading() throws {
        let i = try XCTUnwrap(Invitation(ics))
        XCTAssertEqual(i.method, .request)
        XCTAssertEqual(i.summary, "Contract review, part 2: the long one")
        XCTAssertEqual(i.location, "Room 4\nSecond floor")
        XCTAssertEqual(i.organizer, Address(name: "Nair, Priya", email: "priya@work.example"))
        XCTAssertEqual(i.attendees.map(\.response), [nil, .accepted])
        XCTAssertEqual(i.start, utc("2027-01-04T23:00:00Z"))   // summer time
        XCTAssertEqual(i.end, utc("2027-01-05T00:00:00Z"))
        XCTAssertFalse(i.repeats)
        let winter = try XCTUnwrap(Invitation(ics.replacingOccurrences(of: "20270105", with: "20270705")))
        XCTAssertEqual(winter.start, utc("2027-07-05T00:00:00Z"))
        // The clocks change on Sunday 4 April 2027 at three.
        XCTAssertEqual(Invitation(ics.replacingOccurrences(of: "20270105T10", with: "20270404T02"))?.start, utc("2027-04-03T15:00:00Z"))
        XCTAssertEqual(Invitation(ics.replacingOccurrences(of: "20270105T10", with: "20270404T04"))?.start, utc("2027-04-03T18:00:00Z"))
    }

    func testLastWeekdayOfAMonth() {
        let europe = ics.replacingOccurrences(of: "BYDAY=1SU;BYMONTH=4", with: "BYDAY=-1SU;BYMONTH=10").replacingOccurrences(of: "BYDAY=1SU;BYMONTH=10", with: "BYDAY=-1SU;BYMONTH=3")
        // The last Sunday of March 2027 is the 28th.
        XCTAssertEqual(Invitation(europe.replacingOccurrences(of: "20270105", with: "20270327"))?.start, utc("2027-03-27T00:00:00Z"))
        XCTAssertEqual(Invitation(europe.replacingOccurrences(of: "20270105", with: "20270329"))?.start, utc("2027-03-28T23:00:00Z"))
    }

    func testWholeDays() throws {
        let zone = TimeZone(identifier: "Europe/Lisbon")!
        let i = try XCTUnwrap(Invitation("BEGIN:VCALENDAR\nBEGIN:VEVENT\nUID:1\nDTSTART;VALUE=DATE:20270327\nDTEND;VALUE=DATE:20270329\nEND:VEVENT\nEND:VCALENDAR", timeZone: zone))
        XCTAssertTrue(i.isAllDay)
        XCTAssertEqual(i.method, .publish)
        XCTAssertEqual(i.start, utc("2027-03-27T00:00:00Z"))
        XCTAssertEqual(i.end, utc("2027-03-28T00:00:00Z"))   // the last day, when summer time starts
        XCTAssertEqual(Invitation("BEGIN:VCALENDAR\nBEGIN:VEVENT\nDTSTART:20270327T100000Z\nDURATION:PT1H30M\nEND:VEVENT\nEND:VCALENDAR")?.end, utc("2027-03-27T11:30:00Z"))
        XCTAssertNil(Invitation("BEGIN:VCALENDAR\nEND:VCALENDAR"))
    }

    func testReply() throws {
        let i = try XCTUnwrap(Invitation(ics))
        XCTAssertFalse(i.canReply(from: ["priya@work.example"]))
        let account = Address(name: "Sam Rivera", email: "me@home.example")
        let reply = try XCTUnwrap(i.reply(.accepted, from: account, own: ["me@home.example", "sam@work.example"]))
        XCTAssertEqual(reply.to.email, "priya@work.example")
        let part = MIMEPart.parse(reply.data)
        XCTAssertEqual(part.header("Subject"), "Accepted: Contract review, part 2: the long one")
        XCTAssertEqual(part.type, "multipart/mixed")
        XCTAssertEqual(part.children.map(\.type), ["multipart/alternative", "application/ics"])
        let answer = part.children[0].children[1]
        XCTAssertEqual(answer.type, "text/calendar")
        XCTAssertEqual(answer.parameters["method"], "REPLY")
        for line in answer.text.components(separatedBy: "\r\n") { XCTAssertLessThanOrEqual(line.utf8.count, 75) }

        // Read back, it says the same event, with only the user's answer. The address is the one that was invited.
        let back = try XCTUnwrap(Invitation(answer.text))
        XCTAssertEqual(back.method, .reply)
        XCTAssertEqual(back.start, i.start)
        XCTAssertEqual(back.summary, i.summary)
        XCTAssertEqual(back.attendees, [.init(address: sam, response: .accepted)])
        XCTAssertTrue(answer.text.contains("UID:event-1\r\nSEQUENCE:2\r\n"))
        XCTAssertNil(Invitation(ics.replacingOccurrences(of: "METHOD:REQUEST", with: "METHOD:CANCEL"))?.reply(.accepted, from: account, own: []))
    }

    func testFindsTheEventInAMessage() throws {
        let raw = "Content-Type: multipart/alternative; boundary=b\r\n\r\n--b\r\nContent-Type: text/plain\r\n\r\nHi\r\n--b\r\nContent-Type: text/calendar; method=REQUEST\r\n\r\n\(ics)\r\n--b--\r\n"
        XCTAssertEqual(Invitation.find(in: MIMEPart.parse(Data(raw.utf8)).content.attachments)?.location, "Room 4\nSecond floor")
    }
}

final class ThreadDigestTests: XCTestCase {
    func testLeavesOutQuotations() {
        XCTAssertEqual(ThreadDigest.ownText("Half past works.\r\n\r\nMaya\r\n\r\nOn Sat, 26 Dec 2026 at 10:00, Sam Rivera\r\n<sam@example.com> wrote:\r\n> Can we?\r\n"), "Half past works.\n\nMaya")
        XCTAssertEqual(ThreadDigest.ownText("On Friday we meet.\nSee you\n-- \nMaya\nParis"), "On Friday we meet.\nSee you")
        XCTAssertEqual(ThreadDigest.ownText("Yes.\nFrom: Sam\nSent: Friday\nOld"), "Yes.")
    }

    func testGivesTheNewestMostRoom() {
        let long = String(repeating: "word ", count: 400)
        let all = (1...20).map { (from: "P\($0)", date: "today", text: long) }
        let s = ThreadDigest.text(all, limit: 4000)
        XCTAssertLessThanOrEqual(s.count, 4100)
        XCTAssertTrue(s.contains("From P20, today:"))
        XCTAssertFalse(s.contains("From P1, today:"))
        XCTAssertEqual(ThreadDigest.text([("A", "x", "one"), ("B", "y", "two")], limit: 4000), "From A, x:\none\n\nFrom B, y:\ntwo")
    }
}

/// The script runs in a real web view, set up as in the app: with the message's own scripts turned off.
@MainActor final class FindScriptTests: XCTestCase, WKNavigationDelegate {
    private var loaded: XCTestExpectation?

    nonisolated func webView(_ v: WKWebView, didFinish _: WKNavigation!) { MainActor.assumeIsolated { loaded?.fulfill() } }

    func testFinding() async throws {
        let c = WKWebViewConfiguration()
        c.defaultWebpagePreferences.allowsContentJavaScript = false
        let v = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 300), configuration: c)
        v.navigationDelegate = self
        let e = expectation(description: "loaded")
        loaded = e
        v.loadHTMLString("""
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'"><style>\(FindScript.style)</style>
        <p>The night <b>fer</b>ry (F.1)</p><p>Night\n   ferry</p><p>nig</p><p>ht</p><div style="display:none">night</div>
        """, baseURL: nil)
        await fulfillment(of: [e], timeout: 30)
        func count(_ s: String) async throws -> Int? { try await v.callAsyncJavaScript(FindScript.search, arguments: ["query": s], in: nil, contentWorld: .defaultClient) as? Int }
        func show(_ i: Int) async throws -> [Double]? { try await v.callAsyncJavaScript(FindScript.show, arguments: ["index": i], in: nil, contentWorld: .defaultClient) as? [Double] }
        let word = try await count("night"), across = try await count("Night ferry"), literal = try await count("(f.1)"), dot = try await count("f.r")
        XCTAssertEqual(word, 2)
        XCTAssertEqual(across, 2)
        XCTAssertEqual(literal, 1)
        XCTAssertEqual(dot, 0)
        _ = try await count("night")
        let first = try await show(0), second = try await show(1), none = try await show(2)
        XCTAssertEqual(first?.count, 4)
        XCTAssertLessThan(try XCTUnwrap(first)[1], try XCTUnwrap(second)[1])
        XCTAssertNil(none)
        let cleared = try await count("")
        XCTAssertEqual(cleared, 0)
    }
}
