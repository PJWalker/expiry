import XCTest
@testable import MailCore

/// Runs against a real IMAP server (Dovecot) on localhost:11143 when TEST_IMAP is set. See the workflow.
final class LiveServerTests: XCTestCase {
    private func account() -> Account {
        Account(label: "Live", address: Address(email: "me@example.com"), username: "user-\(UUID().uuidString.prefix(8).lowercased())",
                imap: .init(host: "127.0.0.1", port: 11143, security: .none), smtp: .init(host: "127.0.0.1", port: 1, security: .none))
    }

    private func setUpService() throws -> (Account, MailStore, SyncService, URL) {
        try XCTSkipIf(ProcessInfo.processInfo.environment["TEST_IMAP"] == nil, "no test server")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try MailStore(directory: dir)
        let a = account()
        store.saveAccount(a)
        return (a, store, SyncService(account: a, store: store, password: { "test" }), dir)
    }

    private func outside(_ a: Account) async throws -> IMAPClient {
        let c = IMAPClient(transport: try StreamTransport(host: a.imap.host, port: a.imap.port, security: .none))
        try await c.connect(security: .none)
        try await c.login(user: a.username, password: "test")
        return c
    }

    private func mail(_ subject: String, id: String, references: [String] = []) -> Data {
        var m = OutgoingMessage(from: Address(name: "Søren", email: "s@example.com"))
        m.to = [Address(email: "me@example.com")]
        m.subject = subject
        m.body = "Body of \(subject)"
        m.messageID = id
        m.references = references
        return m.encoded()
    }

    func testRoundTrip() async throws {
        let (a, store, service, dir) = try setUpService()
        defer { try? FileManager.default.removeItem(at: dir) }
        let other = try await outside(a)
        try await other.append(mail("Første", id: "1@example.com"), to: "INBOX", flags: [])
        try await other.append(mail("Re: Første", id: "2@example.com", references: ["1@example.com"]), to: "INBOX", flags: [])
        try await other.append(mail("Big " + String(repeating: "x", count: 200), id: "3@example.com") + Data(repeating: 65, count: 200_000), to: "INBOX", flags: [])

        try await service.sync()
        XCTAssertEqual(store.allMessages().count, 3)
        let first = try XCTUnwrap(store.allMessages().first { $0.messageID == "1@example.com" })
        XCTAssertEqual(first.subject, "Første")
        XCTAssertEqual(first.from.name, "Søren")
        XCTAssertEqual(first.snippet, "Body of Første")
        XCTAssertEqual(Conversation.group(store.allMessages(), in: .inbox, accountID: nil).count, 2)

        // Large bodies are fetched on demand.
        let big = try XCTUnwrap(store.allMessages().first { $0.messageID == "3@example.com" })
        XCTAssertNil(store.body(of: big.id))
        let body = try await service.loadBody(big.id)
        XCTAssertGreaterThan(body.count, 200_000)

        // Archiving creates the Archive folder, moves the message and keeps our row for it.
        store.setFlagged([first.id], true)
        store.archive([first.id, big.id])
        try await service.sync()
        XCTAssertTrue(store.ops(for: a.id).isEmpty)
        let archived = try XCTUnwrap(store.message(first.id))
        XCTAssertEqual(archived.mailbox, store.state(a.id).path(for: .archive))
        XCTAssertTrue(archived.flagged)
        XCTAssertEqual(store.allMessages().count, 3)
        let left = try await other.status(of: "INBOX")
        XCTAssertEqual(left.exists, 1)

        // Undo, on the server too.
        store.moveToInbox([first.id])
        try await service.sync()
        let back = try await other.status(of: "INBOX")
        XCTAssertEqual(back.exists, 2)

        // Changes made elsewhere arrive here.
        let uid = try XCTUnwrap(store.message(first.id)?.uid)
        try await other.setFlag("INBOX", uids: [uid], flag: "\\Flagged", on: false)
        try await other.append(mail("New", id: "4@example.com"), to: "INBOX", flags: [])
        let new = try await service.sync()
        XCTAssertEqual(new.map(\.subject), ["New"])
        XCTAssertEqual(store.message(first.id)?.flagged, false)

        _ = try await other.move("INBOX", uids: [uid], to: store.state(a.id).path(for: .archive)!)
        try await service.sync()
        XCTAssertEqual(store.allMessages().filter(\.isInInbox).count, 2)
        XCTAssertEqual(store.allMessages().count, 4)

        // Server search with non-ASCII text and characters that need care.
        try await service.search("Første \"quoted\\")
        // A match in text beyond the preview is found and reported.
        let long = "From: a@example.com\r\nSubject: Long\r\nMessage-ID: <5@example.com>\r\n\r\n" + String(repeating: "filler text\r\n", count: 4000) + "needle\r\n"
        try await other.append(Data(long.utf8), to: store.state(a.id).path(for: .archive)!, flags: [])
        let rows = try await service.search("needle")
        XCTAssertEqual(rows.compactMap { store.message($0)?.subject }, ["Long"])
        XCTAssertEqual(Conversation.group(store.allMessages(), in: .all, accountID: nil, matching: "needle", including: rows).count, 1)

        // A dropped connection is replaced without an error.
        await service.breakConnection()
        try await service.sync()

        // Older mail can be loaded while a sync runs.
        async let older: Void = service.loadOlder()
        async let current = service.sync()
        _ = try await (older, current)
        let since = try XCTUnwrap(store.state(a.id).sync["INBOX"]?.since)
        XCTAssertLessThan(since, Date().addingTimeInterval(-179 * 86_400))

        // After the server renumbers a mailbox, a waiting change isn't applied to whatever has the number now.
        let safe = try XCTUnwrap(store.allMessages().first { $0.isInInbox })
        store.trash([safe.id])
        store.updateState(a.id) { $0.sync["INBOX"]?.uidValidity += 1 }
        try await service.sync()
        XCTAssertEqual(store.allMessages().filter(\.isInInbox).count, 2)
        await other.logout()
        await service.disconnect()
    }

    func testIdleReportsNewMail() async throws {
        let (a, store, service, dir) = try setUpService()
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = store
        try await service.sync()
        let other = try await outside(a)
        let waiting = Task { try await service.waitForInboxChange() }
        try await Task.sleep(for: .seconds(1))
        try await other.append(mail("Ping", id: "9@example.com"), to: "INBOX", flags: [])
        try await waiting.value
        let new = try await service.sync()
        XCTAssertEqual(new.count, 1)
    }

    func testWrongPassword() async throws {
        let (a, store, _, dir) = try setUpService()
        defer { try? FileManager.default.removeItem(at: dir) }
        let service = SyncService(account: a, store: store, password: { "wrong" })
        do { try await service.sync(); XCTFail("signed in") } catch MailError.authentication { }
    }

    /// Greeting, TLS and capabilities of the servers behind the presets. No account is used.
    func testPresetsSpeakTLS() async throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["TEST_PRESETS"] == nil, "needs the internet")
        for p in [Provider.gmail, .iCloud, .fastmail, .yahoo, .microsoft] {
            let s = p.servers(for: "nobody@example.com")
            let c = IMAPClient(transport: try StreamTransport(host: s.imap.host, port: s.imap.port, security: s.imap.security))
            try await c.connect(security: s.imap.security)
            XCTAssertFalse(c.capabilities.isEmpty, "\(p)")
            if p == .gmail { XCTAssertTrue(c.isGmail) }
            if p == .microsoft { XCTAssertTrue(c.capabilities.contains("AUTH=XOAUTH2")) }
            c.close()
            let features = try await SMTPClient(transport: StreamTransport(host: s.smtp.host, port: s.smtp.port, security: s.smtp.security),
                                                security: s.smtp.security).features()
            XCTAssertTrue(features.contains { $0.uppercased().hasPrefix("AUTH") }, "\(p)")
        }
    }
}
