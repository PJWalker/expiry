import XCTest
@testable import MailCore

private final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T
    init(_ v: T) { stored = v }
    var value: T { get { lock.withLock { stored } } set { lock.withLock { stored = newValue } } }
}

/// Answers each line sent with whatever `reply` returns.
private final class ScriptedTransport: Transport, @unchecked Sendable {
    private let lock = NSLock()
    private var out: Data
    private var sent: [String] = []
    private let reply: @Sendable (String) -> String
    init(greeting: String, reply: @escaping @Sendable (String) -> String) { out = Data(greeting.utf8); self.reply = reply }
    var lines: [String] { lock.withLock { sent } }
    func connect() async throws {}
    func startTLS() async throws {}
    func close() {}
    func read(timeout: TimeInterval) async throws -> Data {
        let d = lock.withLock { defer { out = Data() }; return out }
        if d.isEmpty { throw MailError.connectionClosed }
        return d
    }
    func write(_ data: Data) async throws {
        let line = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
        let answer = reply(line)
        lock.withLock { sent.append(line); out.append(Data(answer.utf8)) }
    }
}

final class MicrosoftTests: XCTestCase {
    private func account() -> Account {
        let s = Provider.microsoft.servers(for: "me@outlook.com")
        return Account(label: "O", address: Address(email: "me@outlook.com"), username: "me@outlook.com", imap: s.imap, smtp: s.smtp, signIn: .microsoft)
    }

    private func fields(_ r: URLRequest) -> [String: String] {
        var c = URLComponents()
        c.percentEncodedQuery = String(decoding: r.httpBody ?? Data(), as: UTF8.self)
        return Dictionary(uniqueKeysWithValues: (c.queryItems ?? []).map { ($0.name, $0.value ?? "") })
    }

    private func idToken(_ claims: String) -> String {
        "h." + Data(claims.utf8).base64EncodedString().replacingOccurrences(of: "=", with: "") + ".s"
    }

    func testGuessAndOldAccounts() throws {
        for a in ["a@outlook.com", "a@Hotmail.co.uk", "a@live.nl", "a@msn.com"] { XCTAssertEqual(Provider.guess(email: a), .microsoft, a) }
        for a in ["a@liveperson.com", "outlook", "a@example.com", "a@outlook"] { XCTAssertEqual(Provider.guess(email: a), .other, a) }
        // Accounts saved by earlier versions have no "signIn".
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(account())) as? [String: Any])
        json["signIn"] = nil
        XCTAssertFalse(try JSONDecoder().decode(Account.self, from: JSONSerialization.data(withJSONObject: json)).usesMicrosoft)
    }

    func testSignIn() async throws {
        // The example in RFC 7636
        XCTAssertEqual(MicrosoftOAuth.challenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"), "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")

        let sent = Box<[String: String]>([:])
        let token = idToken(#"{"preferred_username":"me@outlook.com","name":"Zoë","tid":"9188040d-6c67-4c5b-b112-36a304b66dad"}"#)
        let oauth = MicrosoftOAuth(clientID: "app", redirectURI: "msauth.x://auth") { r in
            sent.value = self.fields(r)
            return (Data(#"{"access_token":"A","refresh_token":"R","expires_in":3600,"id_token":"\#(token)"}"#.utf8), 200)
        }
        let attempt = oauth.attempt(email: "me+x@outlook.com")
        XCTAssertTrue(attempt.url.absoluteString.contains("login_hint=me%2Bx%40outlook.com"))
        XCTAssertTrue(attempt.url.absoluteString.contains("graph.microsoft.com%2FMail.Send"))

        let (tokens, who) = try await oauth.finish(attempt, callback: URL(string: "msauth.x://auth?code=C&state=\(attempt.state)")!)
        XCTAssertEqual(tokens.refresh, "R")
        XCTAssertEqual(who, .init(username: "me@outlook.com", email: "me@outlook.com", name: "Zoë", isPersonal: true))
        XCTAssertEqual(sent.value["code"], "C")
        XCTAssertEqual(sent.value["code_verifier"], attempt.verifier)
        // Tokens can only be fetched for one resource at a time.
        XCTAssertFalse(try XCTUnwrap(sent.value["scope"]).contains("graph"))

        for bad in ["code=C&state=other", "error=access_denied&error_description=No+thanks&state=\(attempt.state)"] {
            do { _ = try await oauth.finish(attempt, callback: URL(string: "msauth.x://auth?\(bad)")!); XCTFail(bad) } catch MailError.authentication { }
        }
    }

    func testTokensAreKeptAndReplaced() async throws {
        let calls = Box<[[String: String]]>([]), saved = Box("R0"), answer = Box("")
        let oauth = MicrosoftOAuth(clientID: "app", redirectURI: "r") { r in
            calls.value.append(self.fields(r))
            let n = calls.value.count
            if !answer.value.isEmpty { return (Data(answer.value.utf8), 400) }
            return (Data(#"{"access_token":"A\#(n)","refresh_token":"R\#(n)","expires_in":3600}"#.utf8), 200)
        }
        let tokens = MicrosoftTokens(oauth: oauth, load: { saved.value }, save: { saved.value = $0 })
        async let one = tokens.access(.mail), two = tokens.access(.mail)
        let both = try await [one, two]
        XCTAssertEqual(both, ["A1", "A1"])
        XCTAssertEqual(saved.value, "R1")
        let graph = try await tokens.access(.graph)
        XCTAssertEqual(graph, "A2")
        XCTAssertEqual(calls.value.last?["refresh_token"], "R1")
        let renewed = try await tokens.access(.mail, replacing: "A1")
        XCTAssertEqual(renewed, "A3")

        // Only a refusal asks the user to sign in. An outage doesn't.
        answer.value = #"{"error":"temporarily_unavailable","error_description":"Later"}"#
        do { _ = try await tokens.access(.mail, replacing: "A3"); XCTFail() } catch MailError.server { }
        answer.value = #"{"error":"invalid_grant","error_description":"AADSTS700082: expired\r\nTrace ID: 1"}"#
        do { _ = try await tokens.access(.mail, replacing: "A3"); XCTFail() } catch MailError.authentication(let s) {
            XCTAssertTrue(s.contains("AADSTS700082") && !s.contains("Trace"))
        }
    }

    func testIMAPUsesTokenAndRenewsItOnce() async throws {
        let transports = Box<[ScriptedTransport]>([]), refused = Box<[String?]>([])
        let good = Credential.xoauth2(user: "me@outlook.com", token: "new")
        XCTAssertEqual(good, Data("user=me@outlook.com\u{1}auth=Bearer new\u{1}\u{1}".utf8).base64EncodedString())
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try MailStore(directory: dir), a = account()
        store.saveAccount(a)
        let service = SyncService(account: a, store: store, credential: { _, old in
            refused.value.append(old)
            return .token(old == nil ? "old" : "new")
        }, makeTransport: { _ in
            let tag = Box("")
            let t = ScriptedTransport(greeting: "* OK ready\r\n") { line in
                if line == good { return "\(tag.value) OK signed in\r\n" }
                let w = line.split(separator: " ").map(String.init)
                guard w.count > 1 else { return "\(tag.value) NO AUTHENTICATE failed.\r\n" }
                tag.value = w[0]
                switch w[1] {
                case "AUTHENTICATE": return "+ \r\n"
                case "CAPABILITY": return "* CAPABILITY IMAP4rev1 AUTH=XOAUTH2 MOVE\r\n\(w[0]) OK done\r\n"
                case "LIST":
                    return "* LIST (\\HasNoChildren) \"/\" INBOX\r\n* LIST (\\HasNoChildren) \"/\" Calendar\r\n* LIST (\\HasNoChildren) \"/\" \"Calendar/Birthdays\"\r\n"
                        + "* LIST (\\HasNoChildren \\Sent) \"/\" \"Sent Items\"\r\n* LIST (\\HasNoChildren) \"/\" Work\r\n\(w[0]) OK done\r\n"
                case "SELECT": return "* 0 EXISTS\r\n* OK [UIDVALIDITY 1] ok\r\n* OK [UIDNEXT 1] ok\r\n\(w[0]) OK done\r\n"
                case "UID": return "* SEARCH\r\n\(w[0]) OK done\r\n"
                default: return "\(w[0]) OK done\r\n"
                }
            }
            transports.value.append(t)
            return t
        })
        try await service.sync()
        XCTAssertEqual(refused.value, [nil, "old"])
        XCTAssertEqual(transports.value.count, 2)
        XCTAssertEqual(store.state(a.id).mailboxes.map(\.name), ["INBOX", "Sent Items", "Work"])
    }

    /// With SMTP on, mail goes that way. With it off, it goes through Graph, once.
    func testSending() async throws {
        for smtpWorks in [true, false] {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: dir) }
            let store = try MailStore(directory: dir), a = account()
            store.saveAccount(a)
            let requests = Box<[URLRequest]>([])
            let smtp = ScriptedTransport(greeting: "220 hi\r\n") { line in
                if line.hasPrefix("EHLO") { return "250-hi\r\n250 AUTH LOGIN XOAUTH2\r\n" }
                if line.hasPrefix("AUTH") {
                    return smtpWorks ? "235 ok\r\n" : "535 5.7.139 Authentication unsuccessful, SmtpClientAuthentication is disabled for the Mailbox.\r\n"
                }
                return line == "DATA" ? "354 go\r\n" : "250 ok\r\n"
            }
            let service = SyncService(account: a, store: store, credential: { resource, _ in .token(resource == .graph ? "G" : "M") },
                                      makeTransport: { _ in smtp }, http: { r in requests.value.append(r); return (Data(), 202) })
            var m = OutgoingMessage(from: a.address)
            m.to = [Address(email: "you@example.com")]
            m.bcc = [Address(email: "hidden@example.com")]
            try await service.send(m)

            XCTAssertTrue(smtp.lines.contains("AUTH XOAUTH2 " + Credential.xoauth2(user: a.username, token: "M")))
            XCTAssertEqual(smtp.lines.contains("DATA"), smtpWorks)
            XCTAssertEqual(requests.value.count, smtpWorks ? 0 : 1)
            if let r = requests.value.first {
                XCTAssertEqual(r.value(forHTTPHeaderField: "Authorization"), "Bearer G")
                let mime = String(decoding: Data(base64Encoded: r.httpBody ?? Data()) ?? Data(), as: UTF8.self)
                XCTAssertTrue(mime.contains("Bcc: hidden@example.com"))
            }
        }
    }

    func testGraphRefusesLargeMail() async throws {
        do {
            try await GraphSender(http: { _ in XCTFail("sent"); return (Data(), 202) }).send(Data(count: GraphSender.limit + 1), token: "t")
            XCTFail("accepted")
        } catch MailError.missing { }
    }
}
