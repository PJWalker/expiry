import XCTest
@testable import MailCore

final class ArrangementTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var calendar: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }

    func mail(_ from: String, _ subject: String, hoursAgo: Double, seen: Bool = true, labels: Set<String> = [], expiresIn: Double? = nil,
              to: String = "me@example.com") -> MessageRecord {
        var m = MessageRecord(accountID: "a", mailbox: "INBOX", uid: 1, messageID: subject, from: Address.parseList(from)[0], subject: subject,
                              received: now.addingTimeInterval(-hoursAgo * 3600), labels: labels.union([Label.inbox]))
        m.seen = seen
        m.to = Address.parseList(to)
        if let expiresIn { m.expiry = Expiry(); m.expiry?.archiveAt = now.addingTimeInterval(expiresIn * 3600) }
        return m
    }
    func talk(_ ms: MessageRecord...) -> Conversation { Conversation(id: ms[0].subject, accountID: "a", messages: ms, matching: ms) }
    func arrange(_ cs: [Conversation], _ g: ListGrouping, _ s: ListSort = .newest, view: MailView = .inbox) -> [ConversationGroup] {
        Arrangement(grouping: g, sort: s, view: view, own: ["me@example.com"], accountNames: ["a": "Home"], now: now, calendar: calendar).groups(cs)
    }
    func shape(_ gs: [ConversationGroup]) -> [String] { gs.map { "\($0.title): " + $0.conversations.map(\.id).joined(separator: ",") } }

    func testSendersFollowTheirNewestMessage() {
        let cs = [talk(mail("Ann <ann@x.com>", "a-old", hoursAgo: 90)), talk(mail("Bob <bob@x.com>", "b", hoursAgo: 5)),
                  talk(mail("Ann Smith <ANN@x.com>", "a-new", hoursAgo: 1)), talk(mail("Cy <cy@x.com>", "c", hoursAgo: 50))]
        XCTAssertEqual(shape(arrange(cs, .sender)), ["Ann Smith: a-new,a-old", "Bob: b", "Cy: c"])
        XCTAssertEqual(shape(arrange(cs, .sender, .oldest)), ["Ann: a-old,a-new", "Cy: c", "Bob: b"])
        XCTAssertEqual(shape(arrange(cs, .none, .subject)), [": a-new,a-old,b,c"])
    }

    func testMostRecentIgnoresTheSort() {
        let cs = (1...5).map { talk(mail("Ann <ann@x.com>", "s\($0)", hoursAgo: Double($0))) }
        let g = arrange(cs, .sender, .oldest)[0]
        XCTAssertEqual(g.conversations.map(\.id), ["s5", "s4", "s3", "s2", "s1"])
        XCTAssertEqual(g.mostRecent(3).map(\.id), ["s1", "s2", "s3"])
        XCTAssertEqual(g.mostRecent(9).count, 5)
    }

    func testYourOwnRepliesDontMoveAConversation() {
        let c = talk(mail("Ann <ann@x.com>", "q", hoursAgo: 3), mail("Me <me@example.com>", "Re: q", hoursAgo: 1, to: "ann@x.com"))
        XCTAssertEqual(arrange([c], .sender).map(\.id), ["sender:ann@x.com"])
        let sent = talk(mail("Me <me@example.com>", "hello", hoursAgo: 1, to: "Dee <dee@x.com>"))
        XCTAssertEqual(arrange([sent], .sender, view: .sent).map(\.title), ["Dee"])
    }

    func testDateGroupsKeepTheirOrder() {
        let cs = [talk(mail("z@x.com", "today", hoursAgo: 1)), talk(mail("a@x.com", "yesterday", hoursAgo: 25)),
                  talk(mail("b@x.com", "week", hoursAgo: 24 * 5)), talk(mail("c@x.com", "old", hoursAgo: 24 * 200))]
        XCTAssertEqual(arrange(cs, .date, .sender).flatMap(\.conversations).map(\.id), ["today", "yesterday", "week", "old"])
        XCTAssertEqual(arrange(cs, .date, .oldest).flatMap(\.conversations).map(\.id), ["old", "week", "yesterday", "today"])
        XCTAssertEqual(arrange(cs, .date).prefix(3).map(\.title), ["Today", "Yesterday", "Previous 7 Days"])
    }

    func testExpiryLabelsAndUnread() {
        let cs = [talk(mail("a@x.com", "keep", hoursAgo: 1)), talk(mail("b@x.com", "week", hoursAgo: 2, expiresIn: 100)),
                  talk(mail("c@x.com", "soon", hoursAgo: 3, seen: false, labels: ["Receipts"], expiresIn: 5))]
        XCTAssertEqual(shape(arrange(cs, .expiry)), ["Within a Day: soon", "Within a Week: week", "Not Expiring: keep"])
        XCTAssertEqual(shape(arrange(cs, .none, .expiring)), [": soon,week,keep"])
        XCTAssertEqual(shape(arrange(cs, .none, .unread)), [": soon,keep,week"])
        XCTAssertEqual(shape(arrange(cs, .label)), ["Receipts: soon", "No Label: keep,week"])
        XCTAssertEqual(shape(arrange(cs, .account)), ["Home: keep,week,soon"])
    }
}
