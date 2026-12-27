import XCTest
@testable import MailCore

/// Plays a small part of Gmail's IMAP server, enough to check the commands sent for label changes.
final class GmailTransport: Transport, @unchecked Sendable {
    private let lock = NSLock()
    private var out = Data("* OK Gimap ready\r\n".utf8)
    private(set) var commands: [String] = []
    var labels = "\\Inbox"

    func connect() async throws {}
    func startTLS() async throws {}
    func close() {}

    func read(timeout: TimeInterval) async throws -> Data {
        lock.withLock { defer { out = Data() }; return out }
    }

    func write(_ data: Data) async throws {
        let line = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
        let words = line.split(separator: " ", maxSplits: 1).map(String.init)
        let tag = words[0], command = words.count > 1 ? words[1] : ""
        lock.withLock {
            commands.append(command)
            var reply = ""
            if command.hasPrefix("CAPABILITY") {
                reply = "* CAPABILITY IMAP4rev1 X-GM-EXT-1 UIDPLUS MOVE IDLE CONDSTORE SASL-IR\r\n"
            } else if command.hasPrefix("LOGIN") {
                if command.hasSuffix("}") { out.append(Data("+ go\r\n".utf8)); return }
            } else if command.hasPrefix("LIST") {
                reply = """
                * LIST (\\HasNoChildren) "/" "INBOX"\r
                * LIST (\\HasNoChildren) "/" "Receipts"\r
                * LIST (\\HasNoChildren \\All) "/" "[Gmail]/All Mail"\r
                * LIST (\\HasNoChildren \\Trash) "/" "[Gmail]/Trash"\r
                * LIST (\\HasNoChildren \\Junk) "/" "[Gmail]/Spam"\r

                """
            } else if command.hasPrefix("SELECT") {
                let n = command.contains("All Mail") ? 1 : 0
                reply = "* \(n) EXISTS\r\n* OK [UIDVALIDITY 1] ok\r\n* OK [UIDNEXT \(10 + n)] ok\r\n* OK [HIGHESTMODSEQ \(commands.count)] ok\r\n"
            } else if command.hasPrefix("UID SEARCH") {
                reply = commands.last { $0.hasPrefix("SELECT") }!.contains("All Mail") ? "* SEARCH 10\r\n" : "* SEARCH\r\n"
            } else if command.hasPrefix("UID FETCH") {
                let body = "From: a@example.com\r\nSubject: Hello\r\nMessage-ID: <m@example.com>\r\n\r\nHi"
                let extra = command.contains("BODY") ? " X-GM-THRID 99 RFC822.SIZE \(body.utf8.count) INTERNALDATE \"20-Dec-2026 10:00:00 +0000\" BODY[]<0> {\(body.utf8.count)}\r\n\(body)" : ""
                reply = "* 1 FETCH (UID 10 FLAGS () X-GM-LABELS (\(labels))\(extra))\r\n"
            } else if command.hasPrefix("UID MOVE") {
                reply = "* OK [COPYUID 5 10 77] moved\r\n"
            } else if !command.hasPrefix("UID STORE") {
                // The rest of a LOGIN literal: only the last piece ends the command.
                if line.hasSuffix("}") { out.append(Data("+ go\r\n".utf8)); return }
                out.append(Data("A\(loginTag()) OK signed in\r\n".utf8)); return
            }
            out.append(Data((reply + "\(tag) OK done\r\n").utf8))
        }
    }
    private func loginTag() -> String { "2" }
}

final class GmailTests: XCTestCase {
    func testLabelsArchiveAndTrash() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try MailStore(directory: dir)
        let account = Account(label: "G", address: Address(email: "me@example.com"), username: "me",
                              imap: .init(host: "localhost", port: 1, security: .none), smtp: .init(host: "localhost", port: 1, security: .none))
        store.saveAccount(account)
        let server = GmailTransport()
        let service = SyncService(account: account, store: store, password: { "pw" }, makeTransport: { _ in server })
        try await service.sync()

        let m = try XCTUnwrap(store.allMessages().first)
        XCTAssertEqual(store.allMessages().count, 1)
        XCTAssertTrue(store.state(account.id).isGmail)
        XCTAssertEqual(m.mailbox, "[Gmail]/All Mail")
        XCTAssertEqual(m.threadKey, "gm:99")
        XCTAssertTrue(m.isInInbox)

        store.setLabel([m.id], "Receipts", true)
        store.archive([m.id])
        XCTAssertFalse(store.message(m.id)!.isInInbox)
        server.labels = "Receipts"
        try await service.sync()
        XCTAssertTrue(server.commands.contains("UID STORE 10 +X-GM-LABELS (\"Receipts\")"))
        XCTAssertTrue(server.commands.contains("UID STORE 10 -X-GM-LABELS (\\Inbox)"))
        XCTAssertEqual(store.message(m.id)?.labels, ["Receipts"])
        XCTAssertTrue(store.ops(for: account.id).isEmpty)

        store.trash([m.id])
        try await service.sync()
        XCTAssertTrue(server.commands.contains("UID MOVE 10 \"[Gmail]/Trash\""))
    }
}
