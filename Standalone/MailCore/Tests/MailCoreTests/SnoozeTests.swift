import XCTest
@testable import MailCore

final class SnoozeTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let inbox = MailboxInfo(path: "INBOX", role: .inbox)
    var dir: URL!
    var store: MailStore!
    var uid: UInt32 = 0

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        store = try MailStore(directory: dir)
        var a = Account(label: "Test", address: Address(email: "me@example.com"), username: "me",
                        imap: .init(host: "localhost", port: 1, security: .none), smtp: .init(host: "localhost", port: 1, security: .none))
        a.id = "acct"
        store.saveAccount(a)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    @discardableResult
    func deliver(_ id: String, answers: String = "", hoursAgo: Double = 1, seen: Bool = true) -> String {
        uid += 1
        let raw = "From: a@example.com\r\nSubject: S\r\nMessage-ID: <\(id)>\r\nReferences: \(answers)\r\n\r\nx"
        let f = FetchedMessage(uid: uid, flags: seen ? ["\\seen"] : [], internalDate: now.addingTimeInterval(-hoursAgo * 3600), size: raw.utf8.count, body: Data(raw.utf8))
        return store.insert([f], accountID: "acct", mailbox: inbox)[0].id
    }
    func shown(_ view: MailView) -> [String] { Conversation.group(store.allMessages(), in: view, accountID: nil).map(\.latest.id) }

    func testSnoozedMailLeavesAndComesBackOnTopUnread() {
        let old = deliver("1@x", hoursAgo: 9), new = deliver("2@x")
        store.setSnooze([old], now.addingTimeInterval(3600), now: now)
        XCTAssertEqual(shown(.inbox), [new])
        XCTAssertEqual(shown(.snoozed), [old])
        XCTAssertTrue(store.wakeSnoozed(now: now).isEmpty)
        XCTAssertEqual(store.wakeSnoozed(now: now.addingTimeInterval(3600)).map(\.id), [old])
        XCTAssertEqual(shown(.inbox), [old, new])
        XCTAssertEqual(shown(.snoozed), [])
        XCTAssertFalse(store.message(old)!.seen)
        XCTAssertEqual(store.ops(for: "acct").map(\.action), [.flag("\\Seen", false)])
    }

    func testSnoozedMailDoesntExpireAndGetsAFreshDay() async {
        let id = deliver("1@x")
        store.overrideExpiry([id], .fleeting, now: now)
        store.setSnooze([id], now.addingTimeInterval(100 * 3600), now: now)
        let clock = Clock()
        let e = ExpiryEngine(store: store, assessor: FakeAssessor())
        e.now = { clock.now }
        clock.now = now.addingTimeInterval(99 * 3600); await e.run()
        XCTAssertTrue(store.message(id)!.isInInbox)
        let back = now.addingTimeInterval(100 * 3600)
        _ = store.wakeSnoozed(now: back)
        XCTAssertEqual(store.message(id)?.expiresAt, back.addingTimeInterval(86_400))
    }

    func testAnAnswerBringsTheConversationBack() {
        let id = deliver("1@x", hoursAgo: 5), other = deliver("3@x", hoursAgo: 5)
        store.setSnooze([id, other], now.addingTimeInterval(9000), now: now)
        deliver("0@x", answers: "<1@x>", hoursAgo: 50)
        XCTAssertNotNil(store.message(id)?.snoozedUntil, "older mail that is downloaded later isn't an answer")
        deliver("2@x", answers: "<1@x>", hoursAgo: 0)
        XCTAssertNil(store.message(id)?.snoozedUntil)
        XCTAssertNotNil(store.message(other)?.snoozedUntil)
    }

    func testArchivingOrMovingEndsIt() {
        let a = deliver("1@x"), b = deliver("2@x")
        store.setSnooze([a, b], now, now: now)
        let before = store.message(a)!
        store.archive([a])
        store.moveToInbox([b])
        XCTAssertNil(store.message(a)?.snoozedUntil)
        XCTAssertNil(store.message(b)?.snoozedUntil)
        store.restore([before])
        XCTAssertEqual(store.message(a)?.snoozedUntil, now)
        store.archive([a])
        store.setSnooze([a], now, now: now)
        XCTAssertNil(store.message(a)?.snoozedUntil, "only Inbox mail can be snoozed")
    }

    func testChoices() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        func choices(_ s: String) -> [String] {
            let f = ISO8601DateFormatter()
            return SnoozeTime.choices(now: f.date(from: s)!, calendar: cal).map { "\($0.title) \(f.string(from: $0.date).prefix(16))" }
        }
        XCTAssertEqual(choices("2026-12-28T10:05:00Z"), // a Monday
                       ["Later Today 2026-12-28T13:15", "Tomorrow 2026-12-29T08:00", "This Weekend 2027-01-02T08:00", "Next Week 2027-01-04T08:00"])
        XCTAssertEqual(choices("2027-01-01T22:00:00Z"), ["Tomorrow 2027-01-02T08:00", "Next Week 2027-01-04T08:00"])   // Friday
        XCTAssertEqual(choices("2027-01-03T22:00:00Z"), ["Tomorrow 2027-01-04T08:00"])   // Sunday
    }
}
