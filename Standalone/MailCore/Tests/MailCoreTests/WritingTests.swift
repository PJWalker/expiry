import AppKit
import XCTest
@testable import MailCore

final class RichTextTests: XCTestCase {
    private func roundTrip(_ html: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(RichText.html(RichText.attributed(html: html)), html, file: file, line: line)
    }

    func testRoundTrips() {
        roundTrip("<div>One</div><div><br></div><div>Two &amp; &lt;three&gt;</div>")
        roundTrip("<div>a <b>b</b> <i>c</i> <u>d</u> <s>e</s></div>")
        roundTrip("<div>See <a href=\"https://example.com/?a=1&amp;b=2\">this</a></div>")
        roundTrip("<div>Before</div><ul><li>One</li><li>Two<ol><li>Deep</li><li>Deeper</li></ol></li><li>Three</li></ul><div>After</div>")
        roundTrip("<div><span style=\"font-size:20px;color:#cc0000\">Big</span></div>")
        roundTrip("<div>&nbsp;two&nbsp; spaces&nbsp;</div>")
        roundTrip("<ul><li>One<br>more</li><li>Two</li></ul>")
        roundTrip("<div style=\"text-align:center\">Middle</div>")
    }

    func testPlainTextStaysPlain() {
        let t = RichText.plain("Hi\n\nThere\n")
        XCTAssertFalse(RichText.isFormatted(t))
        XCTAssertEqual(RichText.plainText(t), "Hi\n\nThere\n")
        XCTAssertTrue(RichText.isFormatted(RichText.attributed(html: "<ul><li>x</li></ul>")))
        XCTAssertTrue(RichText.isFormatted(RichText.attributed(html: "a <b>b</b>")))
    }

    func testPlainVersion() {
        let t = RichText.attributed(html: "<ul><li>One</li><li>Two</li></ul><ol><li>First</li><li>Second</li></ol><div><a href=\"https://example.com\">Site</a> <a href=\"https://example.com\">example.com</a></div>")
        XCTAssertEqual(RichText.plainText(t), "• One\n• Two\n1. First\n2. Second\nSite <https://example.com> example.com")
    }

    func testQuotes() {
        let html = RichText.html(RichText.plain("Yes.\n\nMaya wrote:\n> Shall we?\n>\n> > Deeper\nEnd"))
        XCTAssertEqual(html.components(separatedBy: "<blockquote").count - 1, 2)
        XCTAssertEqual(html.components(separatedBy: "</blockquote>").count - 1, 2)
        XCTAssertFalse(html.contains("&gt;"))
        XCTAssertEqual(RichText.attributed(html: html).string, "Yes.\n\nMaya wrote:\n> Shall we?\n> \n> > Deeper\nEnd")
    }

    func testForeignHTML() {
        let t = RichText.attributed(html: "<html><head><style>p{}</style></head><body>\n<p>One\n  two</p>\n<p onclick=\"x()\">Three<br>four <img src=\"https://t.example/p.gif\"></p><script>x()</script><a href=\"javascript:x()\">no</a></body></html>")
        XCTAssertEqual(t.string.trimmingCharacters(in: .whitespacesAndNewlines), "One two\n\nThree\nfour \n\nno")
        XCTAssertFalse(RichText.isFormatted(t))
    }

    func testPasteDropsTheLook() {
        let t = RichText.cleaned(RichText.attributed(html: "<span style=\"font-size:30px;color:#ff0000\">a <b>b</b></span>"))
        XCTAssertEqual(RichText.html(t), "<div>a <b>b</b></div>")
    }

    func testSignature() {
        let t = RichText.body(signature: "<div><b>Sam</b></div>", quoted: "\nMaya wrote:\n> Hi")
        XCTAssertEqual(t.string, "\n\nSam\n\nMaya wrote:\n> Hi")
        let other = RichText.replacingSignature(in: t, with: "")!
        XCTAssertEqual(other.string, "\n\n\nMaya wrote:\n> Hi")
        XCTAssertEqual(RichText.replacingSignature(in: other, with: "Work")!.string, "\n\nWork\n\nMaya wrote:\n> Hi")
        // A template takes only what was written.
        let reply = NSMutableAttributedString(attributedString: t)
        reply.insert(RichText.plain("Thanks!"), at: 0)
        XCTAssertEqual(RichText.written(reply).string, "Thanks!")
        // Text typed inside the signature survives.
        let edited = NSMutableAttributedString(attributedString: t)
        edited.insert(RichText.plain("mine"), at: 4)
        XCTAssertEqual(RichText.replacingSignature(in: edited, with: "Work")!.string, "\n\nWork\nmine\nMaya wrote:\n> Hi")
        XCTAssertNil(RichText.replacingSignature(in: RichText.plain("x"), with: "Work"))
    }

    func testMessageWithBothVersions() {
        var m = OutgoingMessage(from: Address(email: "a@example.com"))
        m.body = "Hi Zoë"
        m.html = "<div>Hi <b>Zoë</b></div>"
        XCTAssertEqual(MIMEPart.parse(m.encoded()).type, "multipart/alternative")
        m.attachments = [.init(name: "a.txt", type: "text/plain", data: Data("hi".utf8))]
        let p = MIMEPart.parse(m.encoded()), c = p.content
        XCTAssertEqual(p.type, "multipart/mixed")
        XCTAssertEqual(c.plain, "Hi Zoë\r\n")
        XCTAssertTrue(c.html!.contains("<b>Zoë</b>"))
        XCTAssertEqual(c.attachments.count, 1)
        XCTAssertEqual(RichText.html(RichText.attributed(html: c.html!)), "<div>Hi <b>Zoë</b></div>")
    }
}

@MainActor final class RichTextEditingTests: XCTestCase {
    private func view(_ s: String, select: NSRange) -> NSTextView {
        let storage = NSTextStorage(attributedString: RichText.plain(s)), layout = NSLayoutManager(), box = NSTextContainer(size: NSSize(width: 400, height: 1e6))
        storage.addLayoutManager(layout)
        layout.addTextContainer(box)
        let v = NSTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 400), textContainer: box)
        v.isRichText = true
        v.typingAttributes = RichText.base
        v.setSelectedRange(select)
        // The storage owns the layout manager, but nothing owns the storage.
        objc_setAssociatedObject(v, "storage", storage, .OBJC_ASSOCIATION_RETAIN)
        return v
    }
    private func html(_ v: NSTextView) -> String { RichText.html(v.textStorage!) }

    func testBold() {
        let v = view("one two", select: NSRange(location: 4, length: 3))
        RichTextEditing.toggleBold(v)
        XCTAssertEqual(html(v), "<div>one <b>two</b></div>")
        XCTAssertTrue(RichTextEditing.state(v).bold)
        RichTextEditing.toggleItalic(v)
        RichTextEditing.toggleBold(v)
        XCTAssertEqual(html(v), "<div>one <i>two</i></div>")
        RichTextEditing.clear(v)
        XCTAssertFalse(RichText.isFormatted(v.textStorage!))
    }

    func testLists() {
        let v = view("a\nb\nc", select: NSRange(location: 0, length: 3))
        RichTextEditing.toggleList(v, numbered: false)
        XCTAssertEqual(html(v), "<ul><li>a</li><li>b</li></ul><div>c</div>")
        RichTextEditing.toggleList(v, numbered: true)
        XCTAssertEqual(html(v), "<ol><li>a</li><li>b</li></ol><div>c</div>")
        RichTextEditing.toggleList(v, numbered: true)
        XCTAssertEqual(html(v), "<div>a</div><div>b</div><div>c</div>")
    }

    func testReturnContinuesAList() {
        let v = view("", select: NSRange(location: 0, length: 0))
        RichTextEditing.toggleList(v, numbered: true)
        v.insertText("a", replacementRange: v.selectedRange())
        v.insertNewline(nil)
        v.insertText("b", replacementRange: v.selectedRange())
        XCTAssertEqual(html(v), "<ol><li>a</li><li>b</li></ol>")
        // AppKit itself ends the list with a line break.
        XCTAssertEqual(RichText.plainText(v.textStorage!).trimmingCharacters(in: .newlines), "1. a\n2. b")
    }

    func testLinks() {
        let v = view("see site", select: NSRange(location: 4, length: 4))
        XCTAssertTrue(RichTextEditing.setLink(v, "example.com"))
        XCTAssertEqual(html(v), "<div>see <a href=\"https://example.com\">site</a></div>")
        XCTAssertFalse(RichTextEditing.setLink(v, "javascript:x()"))
        v.insertText(" now", replacementRange: v.selectedRange())
        XCTAssertTrue(html(v).hasSuffix("</a> now</div>"), html(v))
        v.setSelectedRange(NSRange(location: 5, length: 0))
        XCTAssertEqual(RichTextEditing.linkTarget(v).range, NSRange(location: 4, length: 4))
        XCTAssertEqual(RichTextEditing.linkTarget(v).link, "https://example.com")
        XCTAssertTrue(RichTextEditing.setLink(v, ""))
        XCTAssertFalse(RichText.isFormatted(v.textStorage!))
        v.setSelectedRange(NSRange(location: 0, length: 0))
        XCTAssertTrue(RichTextEditing.setLink(v, "maya@example.org"))
        XCTAssertTrue(html(v).contains("href=\"mailto:maya@example.org\""))
    }
}

@MainActor final class OutboxTests: XCTestCase {
    private var dir: URL!
    private var store: MailStore!
    private let clock = Clock()

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        store = try MailStore(directory: dir)
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: dir) }

    private func message(_ subject: String, in seconds: Double, scheduled: Bool = false) -> QueuedMessage {
        var m = OutgoingMessage(from: Address(email: "a@example.com"))
        m.subject = subject
        m.bcc = [Address(email: "b@example.com")]
        return QueuedMessage(accountID: "x", message: m, sendAt: clock.now.addingTimeInterval(seconds), isScheduled: scheduled)
    }

    func testWaitsForItsTime() async throws {
        var sent: [String] = []
        let box = Outbox(store: store, now: { [clock] in clock.now }) { sent.append($0.message.subject) }
        try box.add(message("later", in: 100, scheduled: true))
        try box.add(message("soon", in: 10))
        await box.run()
        XCTAssertEqual(sent, [])
        clock.now += 11
        await box.run()
        XCTAssertEqual(sent, ["soon"])
        XCTAssertEqual(box.items.map(\.message.subject), ["later"])
        // Undo Send, and what's left after quitting.
        XCTAssertEqual(Outbox(store: store) { _ in }.items, box.items)
        XCTAssertNotNil(box.take(box.items[0].id))
        XCTAssertTrue(Outbox(store: store) { _ in }.items.isEmpty)
    }

    func testRetriesOnlyWhatIsSafe() async throws {
        var error: Error? = URLError(.notConnectedToInternet), tries = 0, failures = 0
        let box = Outbox(store: store, now: { [clock] in clock.now }) { _ in tries += 1; if let error { throw error } }
        box.onFailure = { _ in failures += 1 }
        try box.add(message("a", in: 0))
        await box.run()
        XCTAssertEqual(box.items[0].state, .waiting)
        XCTAssertNotNil(box.items[0].delay)
        await box.run()
        XCTAssertEqual(tries, 1)
        clock.now += 20
        error = MailError.unconfirmed
        await box.run()
        XCTAssertNotNil(box.items[0].problem)
        XCTAssertEqual(failures, 1)
        clock.now += 10_000
        await box.run()
        XCTAssertEqual(tries, 2)
        error = nil
        box.sendNow(box.items[0].id)
        await box.run()
        XCTAssertTrue(box.items.isEmpty)
    }

    func testCrashWhileSendingDoesNotSendTwice() async throws {
        var m = message("a", in: 0)
        m.state = .sending
        XCTAssertTrue(store.saveToOutbox(m))
        var sent = 0
        let box = Outbox(store: store) { _ in sent += 1 }
        await box.run()
        XCTAssertEqual(sent, 0)
        XCTAssertEqual(box.failed.count, 1)
    }

    func testUnfinishedMessagesAreKeptButNeverSent() async throws {
        var m = message("a", in: 0)
        m.state = .editing
        try Outbox(store: store) { _ in }.add(m)
        var sent = 0
        let box = Outbox(store: store, now: { [clock] in clock.now }) { _ in sent += 1 }
        clock.now += 100
        await box.run()
        await box.flush()
        XCTAssertEqual(sent, 0)
        XCTAssertEqual(box.unfinished.map(\.id), [m.id])
        XCTAssertTrue(box.pending.isEmpty && box.scheduled.isEmpty && box.failed.isEmpty)
    }

    func testQuittingSendsWhatWasHeldBack() async throws {
        var sent: [String] = []
        let box = Outbox(store: store, now: { [clock] in clock.now }) { sent.append($0.message.subject) }
        try box.add(message("held", in: 10))
        try box.add(message("later", in: 100, scheduled: true))
        await box.flush()
        XCTAssertEqual(sent, ["held"])
    }

    func testSuggestedTimes() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Europe/Berlin")!
        func titles(_ day: Int, _ hour: Int) -> [String] {
            SendTime.suggestions(now: cal.date(from: DateComponents(year: 2027, month: 1, day: day, hour: hour))!, calendar: cal).map(\.title)
        }
        XCTAssertEqual(titles(6, 10), ["Tonight", "Tomorrow Morning", "Monday Morning"])   // Wednesday
        XCTAssertEqual(titles(3, 22), ["Tomorrow Morning"])                                // Sunday: tomorrow is Monday
        XCTAssertEqual(titles(4, 22), ["Tomorrow Morning", "Monday Morning"])              // Monday
        XCTAssertEqual(titles(6, 1), ["This Morning", "Tonight", "Tomorrow Morning", "Monday Morning"])
        XCTAssertTrue(SendTime.suggestions(now: clock.now, calendar: cal).allSatisfy { $0.date > clock.now })
    }
}

final class AddressBookTests: XCTestCase {
    private func record(from: String, to: String = "me@example.com", sent: Bool = false, daysAgo: Double = 1) -> MessageRecord {
        var m = MessageRecord(accountID: "x", mailbox: "INBOX", uid: 1, messageID: "", from: Address.parseList(from)[0], subject: "",
                              received: Date().addingTimeInterval(-daysAgo * 86_400), labels: [sent ? Label.sent : Label.inbox])
        m.to = Address.parseList(to)
        return m
    }

    func testSuggestions() {
        let book = AddressBook(messages: [
            record(from: "Maya Chen <maya@example.org>"), record(from: "Mark Hill <mark@example.org>", daysAgo: 0.1),
            record(from: "me@example.com", to: "\"Müller, Jörg\" <jm@example.net>, maya@example.org", sent: true),
            record(from: "Shop <no-reply@shop.example>"),
        ], contacts: [Address(name: "Marta Ruiz", email: "Marta@example.com")], own: ["me@example.com"])
        XCTAssertEqual(book.suggestions(for: "ma").map(\.email), ["maya@example.org", "marta@example.com", "mark@example.org"])
        XCTAssertEqual(book.suggestions(for: "chen m").map(\.name), ["Maya Chen"])
        XCTAssertEqual(book.suggestions(for: "jorg").map(\.email), ["jm@example.net"])
        XCTAssertEqual(book.suggestions(for: "maya@ex").count, 1)
        XCTAssertEqual(book.suggestions(for: "shop"), [])
        XCTAssertEqual(book.suggestions(for: "me@"), [])
        XCTAssertEqual(book.suggestions(for: " "), [])
        XCTAssertEqual(book.suggestions(for: "maya", excluding: [Address(email: "Maya@example.org")]), [])
    }

    func testCompleting() {
        let a = Address(name: "Ruiz, Marta", email: "marta@example.com")
        XCTAssertEqual(AddressBook.completing("mar", with: a), "\"Ruiz, Marta\" <marta@example.com>, ")
        let two = AddressBook.completing("\"Ruiz, Marta\" <marta@example.com>, ma", with: Address(email: "x@example.com"))
        XCTAssertEqual(Address.parseList(two).map(\.email), ["marta@example.com", "x@example.com"])
    }
}
