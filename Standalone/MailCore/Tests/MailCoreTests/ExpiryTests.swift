import XCTest
@testable import MailCore

struct FakeAssessor: MessageAssessor {
    var unavailableReason: String?
    var result: @Sendable (MessageRecord) throws -> Assessment = { _ in Assessment(category: .fleeting, reason: "test") }
    var obsoleteIndices: [Int] = []
    func assess(_ m: MessageRecord, text: String, facts: [String]) async throws -> Assessment { try result(m) }
    func obsolete(newest: MessageRecord, older: [MessageRecord]) async throws -> (indices: [Int], reason: String) { (obsoleteIndices, "test") }
}

final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 1_800_000_000) }

final class ExpiryTests: XCTestCase {
    let clock = Clock()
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
        a.addedAt = clock.now.addingTimeInterval(-3600)
        store.saveAccount(a)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    @discardableResult
    func deliver(_ subject: String = "Hi", from: String = "shop@example.com", hoursAgo: Double = 0) -> String {
        uid += 1
        let raw = "From: \(from)\r\nSubject: \(subject)\r\nMessage-ID: <\(uid)@example.com>\r\n\r\nBody"
        let f = FetchedMessage(uid: uid, internalDate: clock.now.addingTimeInterval(-hoursAgo * 3600), size: raw.utf8.count, body: Data(raw.utf8))
        return store.insert([f], accountID: "acct", mailbox: inbox)[0].id
    }
    func engine(_ a: FakeAssessor = FakeAssessor()) -> ExpiryEngine {
        let e = ExpiryEngine(store: store, assessor: a)
        let clock = clock
        e.now = { clock.now }
        return e
    }
    func advance(hours: Double) { clock.now += hours * 3600 }

    func testFleetingMailIsArchivedAfterADay() async {
        let id = deliver()
        let e = engine()
        await e.run()
        XCTAssertEqual(store.message(id)?.expiry?.category, .fleeting)
        advance(hours: 23); await e.run()
        XCTAssertTrue(store.message(id)!.isInInbox)
        advance(hours: 2); await e.run()
        XCTAssertFalse(store.message(id)!.isInInbox)
        XCTAssertNotNil(store.message(id)?.expiredAt)
        XCTAssertEqual(store.ops(for: "acct").map(\.action), [.moveToRole(.archive)])
        XCTAssertEqual(store.logEntries().map(\.event), [.expired, .assessed])
    }

    func testHandledMailNeverExpires() async {
        let flagged = deliver("a", from: "a@example.com"), due = deliver("b", from: "b@example.com")
        let e = engine()
        await e.run()
        store.setFlagged([flagged], true)
        store.setDue([due], clock.now)
        advance(hours: 100); await e.run()
        XCTAssertTrue(store.message(flagged)!.isInInbox)
        XCTAssertTrue(store.message(due)!.isInInbox)
        // Removing the flag gives a fresh day instead of archiving at once.
        store.setFlagged([flagged], false, now: clock.now)
        await e.run()
        XCTAssertTrue(store.message(flagged)!.isInInbox)
        advance(hours: 25); await e.run()
        XCTAssertFalse(store.message(flagged)!.isInInbox)
    }

    func testDatedMailLeavesTheDayAfter() async {
        let concert = clock.now.addingTimeInterval(5 * 86_400)
        let id = deliver()
        await engine(FakeAssessor(result: { _ in Assessment(category: .dated, until: concert, reason: "") })).run()
        let expected = Calendar.current.date(byAdding: .day, value: 2, to: Calendar.current.startOfDay(for: concert))
        XCTAssertEqual(store.message(id)?.expiresAt, expected)
    }

    func testNoDateOrNoModelMeansKeep() async {
        let a = deliver("a", from: "a@example.com")
        await engine(FakeAssessor(result: { _ in Assessment(category: .dated, until: nil, reason: "") })).run()
        XCTAssertEqual(store.message(a)?.expiry?.category, .needsAttention)
        let b = deliver("b", from: "b@example.com")
        let problem = await engine(FakeAssessor(unavailableReason: "off")).run()
        XCTAssertEqual(problem, "off")
        XCTAssertEqual(store.message(b)?.expiry?.category, .unassessed)
        XCTAssertNil(store.message(b)?.expiresAt)
    }

    func testOldMailIsLeftAloneUntilAsked() async {
        let old = deliver(hoursAgo: 72)
        let e = engine()
        await e.run()
        XCTAssertNil(store.message(old)?.expiry)
        e.assessExisting(since: nil)
        await e.run()
        XCTAssertTrue(store.message(old)!.isInInbox, "gets a day's grace")
        advance(hours: 25); await e.run()
        XCTAssertFalse(store.message(old)!.isInInbox)
    }

    func testRulesAndOverridesBeatTheModel() async {
        store.setSenderRule("Boss@example.com", outcome: .keep)
        let kept = deliver("x", from: "Boss <boss@example.com>"), mine = deliver("y")
        let e = engine()
        await e.run()
        XCTAssertEqual(store.message(kept)?.expiry?.source, .rule)
        XCTAssertNil(store.message(kept)?.expiresAt)
        store.overrideExpiry([mine], .needsAttention, now: clock.now)
        advance(hours: 48); await e.run()
        XCTAssertTrue(store.message(mine)!.isInInbox)
    }

    func testBuiltInRulesWorkWithoutTheModelAndGiveWayToTheUser() async {
        let code = deliver("Your parcel is out for delivery", from: "noreply@example.com")
        await engine(FakeAssessor(unavailableReason: "off")).run()
        XCTAssertEqual(store.message(code)?.expiry?.source, .builtIn)
        XCTAssertEqual(store.message(code)?.expiry?.category, .fleeting)
        store.setSenderRule("post@example.com", outcome: .keep)
        let ruled = deliver("Your parcel is out for delivery", from: "post@example.com")
        await engine().run()
        XCTAssertEqual(store.message(ruled)?.expiry?.source, .rule)
        XCTAssertNil(store.message(ruled)?.expiresAt)
    }

    func testMailFromPeopleTheUserWritesToIsKept() async {
        let sent = MailboxInfo(path: "Sent", role: .sent)
        let raw = "From: me@example.com\r\nTo: Sam <Sam@example.org>\r\nSubject: Hi\r\nMessage-ID: <s1@example.com>\r\n\r\nHi"
        store.insert([FetchedMessage(uid: 900, internalDate: clock.now, size: raw.utf8.count, body: Data(raw.utf8))], accountID: "acct", mailbox: sent)
        let known = deliver("Hello", from: "sam@example.org"), other = deliver("Hello", from: "kim@example.org")
        await engine().run()
        XCTAssertEqual(store.message(known)?.expiry?.category, .needsAttention)
        XCTAssertEqual(store.message(known)?.expiry?.source, .builtIn)
        XCTAssertEqual(store.message(other)?.expiry?.source, .model)
    }

    func testNewestReplacesOlder() async {
        let old = deliver("Shipped", hoursAgo: 0.5), other = deliver("Other", from: "x@example.com")
        let e = engine(FakeAssessor(obsoleteIndices: [0]))
        await e.run()
        advance(hours: 0.1)
        let new = deliver("Delivered")
        await e.run()
        XCTAssertFalse(store.message(old)!.isInInbox)
        XCTAssertTrue(store.message(new)!.isInInbox)
        XCTAssertTrue(store.message(other)!.isInInbox)
    }

    func testNeverExpireRuleHoldsAgainstNewerMail() async {
        store.setSenderRule("shop@example.com", outcome: .keep)
        let old = deliver("One", hoursAgo: 0.5)
        deliver("Two")
        await engine(FakeAssessor(obsoleteIndices: [0])).run()
        XCTAssertTrue(store.message(old)!.isInInbox)
    }

    func testReplacedOldMailStillGetsItsDay() async {
        let old = deliver("One", hoursAgo: 72)
        deliver("Two", hoursAgo: 71)
        let e = engine(FakeAssessor(obsoleteIndices: [0]))
        e.assessExisting(since: nil)
        await e.run()
        XCTAssertTrue(store.message(old)!.isInInbox)
        advance(hours: 25); await e.run()
        XCTAssertFalse(store.message(old)!.isInInbox)
    }

    func testMailSeenLateStaysAFullDay() async {
        let id = deliver(hoursAgo: 0.9)
        advance(hours: 22.9)   // the app wasn't running
        let e = engine()
        await e.run()
        advance(hours: 5); await e.run()
        XCTAssertTrue(store.message(id)!.isInInbox)
        advance(hours: 20); await e.run()
        XCTAssertFalse(store.message(id)!.isInInbox)
    }

    func testBusyModelIsAskedAgain() async {
        let id = deliver()
        let problem = await engine(FakeAssessor(result: { _ in throw AssessmentPostponed("busy") })).run()
        XCTAssertEqual(problem, "busy")
        XCTAssertEqual(store.message(id)?.expiry?.category, .unassessed)
        await engine().run()
        XCTAssertEqual(store.message(id)?.expiry?.category, .fleeting)
    }

    func testMovedBackElsewhereKeeps() async {
        let all = MailboxInfo(path: "[Gmail]/All Mail", role: .all)
        store.updateState("acct") { $0.isGmail = true; $0.mailboxes = [all] }
        let raw = "From: a@example.com\r\nSubject: S\r\nMessage-ID: <g@example.com>\r\n\r\nx"
        var f = FetchedMessage(uid: 500, internalDate: clock.now, size: raw.utf8.count, body: Data(raw.utf8))
        f.gmailLabels = ["\\Inbox"]
        let id = store.insert([f], accountID: "acct", mailbox: all)[0].id
        let e = engine()
        await e.run(); advance(hours: 25); await e.run()
        XCTAssertFalse(store.message(id)!.isInInbox)
        store.finishOps(store.ops(for: "acct").map(\.seq))
        store.applyFlags([f], asked: [500], accountID: "acct", mailbox: all)
        advance(hours: 100); await e.run()
        XCTAssertTrue(store.message(id)!.isInInbox)
    }

    func testNothingIsStoredForARemovedAccount() {
        store.removeAccount("acct")
        store.updateState("acct") { $0.isGmail = true }
        let raw = "Subject: late\r\n\r\nx"
        XCTAssertTrue(store.insert([FetchedMessage(uid: 1, body: Data(raw.utf8))], accountID: "acct", mailbox: inbox).isEmpty)
        XCTAssertFalse(store.state("acct").isGmail)
    }

    func testMovingBackToInboxKeeps() async {
        let id = deliver()
        let e = engine()
        await e.run(); advance(hours: 25); await e.run()
        store.moveToInbox([id])
        advance(hours: 100); await e.run()
        XCTAssertTrue(store.message(id)!.isInInbox)
    }

    func testUndoRestoresOnServerToo() {
        let id = deliver()
        let before = store.message(id)!
        store.trash([id])
        store.restore([before])
        XCTAssertEqual(store.message(id), before)
        XCTAssertEqual(store.ops(for: "acct").map(\.action), [.moveToRole(.trash), .moveToPath("INBOX")])
    }

    func testEverythingSurvivesARestart() throws {
        let id = deliver("Persist")
        store.setFlagged([id], true)
        store.setSenderRule("a@example.com", outcome: .fleeting)
        let again = try MailStore(directory: dir)
        XCTAssertEqual(again.message(id), store.message(id))
        XCTAssertEqual(again.ops(for: "acct"), store.ops(for: "acct"))
        XCTAssertEqual(again.rules, store.rules)
        XCTAssertEqual(again.accounts, store.accounts)
    }

    func testConversationsJoinWhenALinkArrives() {
        func add(_ n: UInt32, _ mid: String, _ refs: String) {
            let raw = "From: a@example.com\r\nSubject: S\r\nMessage-ID: <\(mid)>\r\nReferences: \(refs)\r\n\r\nx"
            store.insert([FetchedMessage(uid: n, internalDate: clock.now, size: raw.utf8.count, body: Data(raw.utf8))], accountID: "acct", mailbox: inbox)
        }
        add(101, "a@x", ""); add(102, "c@x", "<b@x>")
        XCTAssertEqual(Conversation.group(store.allMessages(), in: .inbox, accountID: nil).count, 2)
        add(103, "b@x", "<a@x>")
        let c = Conversation.group(store.allMessages(), in: .inbox, accountID: nil)
        XCTAssertEqual(c.count, 1)
        XCTAssertEqual(c[0].messages.count, 3)
    }

    func testConversationExpiresOnlyWhenAllItsInboxMailDoes() async {
        let a = deliver("a")
        await engine().run()
        var m = store.message(a)!
        var other = m
        other.id = "other"; other.expiry = nil
        XCTAssertNil(Conversation(id: "x", accountID: "acct", messages: [m, other], matching: [m]).expiresAt)
        m.labels = [Label.archive]
        XCTAssertNil(Conversation(id: "x", accountID: "acct", messages: [m], matching: [m]).expiresAt)
    }
}
