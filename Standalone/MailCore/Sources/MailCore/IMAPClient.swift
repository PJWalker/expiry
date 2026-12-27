import Foundation

public struct MailboxInfo: Codable, Hashable, Sendable, Identifiable {
    public enum Role: String, Codable, Sendable, CaseIterable {
        case inbox, all, archive, sent, drafts, junk, trash, flagged, important
    }
    public var path: String        // as the server spells it (modified UTF-7)
    public var name: String        // decoded, for display
    public var delimiter: String?
    public var role: Role?
    public var selectable: Bool
    public var id: String { path }

    public init(path: String, name: String? = nil, delimiter: String? = "/", role: Role? = nil, selectable: Bool = true) {
        self.path = path
        self.name = name ?? ModifiedUTF7.decode(path)
        self.delimiter = delimiter
        self.role = role
        self.selectable = selectable
    }
}

public struct MailboxStatus: Equatable, Sendable {
    public var exists = 0
    public var uidValidity: UInt32 = 0
    public var uidNext: UInt32 = 0
    public var highestModSeq: UInt64?
}

public struct FetchedMessage: Sendable {
    public var uid: UInt32
    public var flags: Set<String> = []
    public var internalDate: Date?
    public var size: Int?
    public var body: Data?
    public var gmailThreadID: String?
    public var gmailLabels: [String]?

    public init(uid: UInt32, flags: Set<String> = [], internalDate: Date? = nil, size: Int? = nil, body: Data? = nil) {
        self.uid = uid; self.flags = flags; self.internalDate = internalDate; self.size = size; self.body = body
    }
}

/// One IMAP connection. Commands are serialised, so several callers can share it.
public final class IMAPClient: @unchecked Sendable {
    private let transport: Transport
    private let lock = AsyncLock()
    private var buffer: [UInt8] = []
    private var nextTag = 0
    private var selected: String?
    private var selectedStatus = MailboxStatus()
    public private(set) var capabilities: Set<String> = []
    /// Set after any transport or parse failure: the stream can't be trusted any more.
    public private(set) var isBroken = false

    public var isGmail: Bool { capabilities.contains("X-GM-EXT-1") }

    public init(transport: Transport) { self.transport = transport }

    public enum Part { case text(String), literal(Data) }

    public struct Result {
        public var data: [[IMAPValue]] = []
        public var codes: [String] = []
        public var text = ""
    }

    // MARK: Session

    public func connect(security: ConnectionSecurity) async throws {
        try await locked {
            try await self.transport.connect()
            guard case .status(_, let status, let code, let text) = try await self.readResponse(), status != "BYE" else {
                throw MailError.protocolError("no greeting")
            }
            _ = text
            self.noteCapabilities(code: code)
            if security == .startTLS {
                _ = try await self.run([.text("STARTTLS")])
                // Anything sent before the TLS handshake must be discarded (injection).
                self.buffer = []
                self.capabilities = []
                try await self.transport.startTLS()
            }
            if self.capabilities.isEmpty { try await self.loadCapabilities() }
        }
    }

    public func login(user: String, _ credential: Credential) async throws {
        try await locked {
            do {
                self.capabilities.remove("X-GM-EXT-1")
                switch credential {
                case .token(let token):
                    _ = try await self.run([.text("AUTHENTICATE XOAUTH2")], continuation: Credential.xoauth2(user: user, token: token))
                case .password(let password) where self.capabilities.contains("AUTH=PLAIN"):
                    let token = Data("\0\(user)\0\(password)".utf8).base64EncodedString()
                    _ = try await self.run([.text("AUTHENTICATE PLAIN")], continuation: token)
                case .password(let password):
                    _ = try await self.run([.text("LOGIN "), .literal(Data(user.utf8)), .text(" "), .literal(Data(password.utf8))])
                }
            } catch MailError.server(let text) {
                throw MailError.authentication(text)
            }
            try await self.loadCapabilities()   // may change after sign-in
        }
    }

    public func login(user: String, password: String) async throws { try await login(user: user, .password(password)) }

    public func logout() async {
        try? await locked { _ = try await self.run([.text("LOGOUT")]) }
        transport.close()
    }

    public func close() { transport.close() }

    // MARK: Mailboxes

    public func listMailboxes() async throws -> [MailboxInfo] {
        try await locked {
            let result = try await self.run([.text("LIST \"\" \"*\"")])
            return Self.assignRoles(result.data.compactMap(Self.mailbox))
        }
    }

    private static func mailbox(_ v: [IMAPValue]) -> MailboxInfo? {
        guard v.count >= 4, v[0].text?.uppercased() == "LIST", let attrs = v[1].list, let path = v[3].text else { return nil }
        let a = Set(attrs.compactMap { $0.text?.lowercased() })
        let role: MailboxInfo.Role? =
            path.uppercased() == "INBOX" ? .inbox
            : a.contains("\\all") ? .all : a.contains("\\archive") ? .archive
            : a.contains("\\sent") ? .sent : a.contains("\\drafts") ? .drafts
            : a.contains("\\junk") ? .junk : a.contains("\\trash") ? .trash
            : a.contains("\\flagged") ? .flagged : a.contains("\\important") ? .important : nil
        return MailboxInfo(path: path, delimiter: v[2].text, role: role,
                           selectable: !a.contains("\\noselect") && !a.contains("\\nonexistent"))
    }

    /// Servers without special-use attributes: fall back to the usual names.
    static func assignRoles(_ boxes: [MailboxInfo]) -> [MailboxInfo] {
        let names: [(MailboxInfo.Role, [String])] = [
            (.archive, ["archive", "archives"]), (.sent, ["sent", "sent messages", "sent items", "sent mail"]),
            (.drafts, ["drafts"]), (.junk, ["junk", "spam", "junk e-mail", "bulk mail"]),
            (.trash, ["trash", "deleted messages", "deleted items"]),
        ]
        var out = boxes
        for (role, candidates) in names where !out.contains(where: { $0.role == role }) {
            for name in candidates {
                let hit = out.firstIndex { box in
                    let lower = box.name.lowercased()
                    return box.role == nil && box.selectable
                        && (lower == name || lower == "inbox" + (box.delimiter ?? "/") + name)
                }
                if let hit { out[hit].role = role; break }
            }
        }
        return out
    }

    public func createMailbox(_ path: String) async throws {
        try await locked { _ = try await self.run([.text("CREATE " + Self.quote(path))]) }
    }

    /// Selects the mailbox afresh, so the returned status is current.
    public func status(of mailbox: String) async throws -> MailboxStatus {
        try await locked { try await self.select(mailbox) }
    }

    /// UIDs are only meaningful together with this number.
    public func uidValidity(of mailbox: String) async throws -> UInt32 {
        try await inMailbox(mailbox) { self.selectedStatus.uidValidity }
    }

    private func select(_ mailbox: String) async throws -> MailboxStatus {
        selected = nil
        let condstore = capabilities.contains("CONDSTORE") ? " (CONDSTORE)" : ""
        let r = try await run([.text("SELECT " + Self.quote(mailbox) + condstore)])
        var s = MailboxStatus()
        for d in r.data where d.count >= 2 && d[1].text?.uppercased() == "EXISTS" { s.exists = Int(d[0].text ?? "") ?? 0 }
        for code in r.codes {
            let w = code.split(separator: " ")
            guard w.count >= 2 else { continue }
            switch w[0].uppercased() {
            case "UIDVALIDITY": s.uidValidity = UInt32(w[1]) ?? 0
            case "UIDNEXT": s.uidNext = UInt32(w[1]) ?? 0
            case "HIGHESTMODSEQ": s.highestModSeq = UInt64(w[1])
            default: break
            }
        }
        selected = mailbox
        selectedStatus = s
        return s
    }

    // MARK: Messages

    /// `criteria` is sent as given. Pass text from the user through `quote` or `searchText`.
    public func search(_ mailbox: String, _ criteria: [Part]) async throws -> [UInt32] {
        try await inMailbox(mailbox) {
            let r = try await self.run([.text("UID SEARCH ")] + criteria)
            return r.data.filter { $0.first?.text?.uppercased() == "SEARCH" }
                .flatMap { $0.dropFirst().compactMap { UInt32($0.text ?? "") } }
        }
    }

    public func search(_ mailbox: String, _ criteria: String) async throws -> [UInt32] {
        try await search(mailbox, [.text(criteria)])
    }

    /// Flags, dates and the first `bodyLimit` bytes of each message. Doesn't mark anything as read.
    public func fetch(_ mailbox: String, uids: [UInt32], bodyLimit: Int?) async throws -> [FetchedMessage] {
        guard !uids.isEmpty else { return [] }
        let gmail = isGmail ? " X-GM-THRID X-GM-LABELS" : ""
        let body = bodyLimit.map { "BODY.PEEK[]<0.\($0)>" } ?? "BODY.PEEK[]"
        return try await fetch(mailbox, uids, "(UID FLAGS INTERNALDATE RFC822.SIZE \(body)\(gmail))")
    }

    public func fetchFlags(_ mailbox: String, uids: [UInt32]) async throws -> [FetchedMessage] {
        guard !uids.isEmpty else { return [] }
        return try await fetch(mailbox, uids, isGmail ? "(UID FLAGS X-GM-LABELS)" : "(UID FLAGS)")
    }

    private func fetch(_ mailbox: String, _ uids: [UInt32], _ items: String) async throws -> [FetchedMessage] {
        try await inMailbox(mailbox) {
            let r = try await self.run([.text("UID FETCH \(UIDSet.encode(uids)) \(items)")])
            let wanted = Set(uids)
            var byUID: [UInt32: FetchedMessage] = [:]
            for m in r.data.compactMap(Self.fetched) where wanted.contains(m.uid) {
                // A server may add an unsolicited flags-only FETCH; keep the fuller one.
                if let old = byUID[m.uid], old.body != nil, m.body == nil { continue }
                byUID[m.uid] = m
            }
            return byUID.values.sorted { $0.uid < $1.uid }
        }
    }

    static func fetched(_ v: [IMAPValue]) -> FetchedMessage? {
        guard v.count >= 3, v[1].text?.uppercased() == "FETCH", let items = v[2].list else { return nil }
        var m = FetchedMessage(uid: 0)
        var i = 0
        while i + 1 < items.count {
            let value = items[i + 1]
            switch items[i].text?.uppercased() ?? "" {
            case "UID": m.uid = UInt32(value.text ?? "") ?? 0
            case "FLAGS": m.flags = Set((value.list ?? []).compactMap { $0.text?.lowercased() })
            case "INTERNALDATE": m.internalDate = value.text.flatMap(MailDates.internalDate)
            case "RFC822.SIZE": m.size = Int(value.text ?? "")
            case "X-GM-THRID": m.gmailThreadID = value.text
            case "X-GM-LABELS": m.gmailLabels = (value.list ?? []).compactMap { $0.text.map(ModifiedUTF7.decode) }
            case let key where key.hasPrefix("BODY["): m.body = value.data
            default: break
            }
            i += 2
        }
        return m.uid == 0 ? nil : m
    }

    public func setFlag(_ mailbox: String, uids: [UInt32], flag: String, on: Bool) async throws {
        try await store(mailbox, uids, (on ? "+" : "-") + "FLAGS.SILENT (\(flag))")
    }

    /// Gmail only. System labels look like "\Inbox" and must not be quoted.
    public func setGmailLabel(_ mailbox: String, uids: [UInt32], label: String, on: Bool) async throws {
        let l = label.hasPrefix("\\") ? label : Self.quote(ModifiedUTF7.encode(label))
        try await store(mailbox, uids, (on ? "+" : "-") + "X-GM-LABELS (\(l))")
    }

    private func store(_ mailbox: String, _ uids: [UInt32], _ change: String) async throws {
        guard !uids.isEmpty else { return }
        try await inMailbox(mailbox) { _ = try await self.run([.text("UID STORE \(UIDSet.encode(uids)) \(change)")]) }
    }

    /// Moves messages and returns their new UIDs, keyed by old UID, where the server reports them.
    public func move(_ mailbox: String, uids: [UInt32], to destination: String) async throws -> [UInt32: UInt32] {
        guard !uids.isEmpty else { return [:] }
        return try await inMailbox(mailbox) {
            let set = UIDSet.encode(uids)
            let r: Result
            if self.capabilities.contains("MOVE") {
                r = try await self.run([.text("UID MOVE \(set) " + Self.quote(destination))])
            } else {
                r = try await self.run([.text("UID COPY \(set) " + Self.quote(destination))])
                _ = try await self.run([.text("UID STORE \(set) +FLAGS.SILENT (\\Deleted)")])
                // A plain EXPUNGE would also remove messages other clients marked, so it is never sent.
                if self.capabilities.contains("UIDPLUS") { _ = try await self.run([.text("UID EXPUNGE \(set)")]) }
            }
            for code in r.codes {
                let w = code.split(separator: " ")
                guard w.count == 4, w[0].uppercased() == "COPYUID" else { continue }
                let from = UIDSet.decode(String(w[2])), to = UIDSet.decode(String(w[3]))
                guard from.count == to.count else { continue }
                return Dictionary(zip(from, to), uniquingKeysWith: { a, _ in a })
            }
            return [:]
        }
    }

    public func append(_ message: Data, to mailbox: String, flags: [String]) async throws {
        try await locked {
            _ = try await self.run([.text("APPEND \(Self.quote(mailbox)) (\(flags.joined(separator: " "))) "), .literal(message)])
        }
    }

    /// Waits until the server reports a change in the mailbox. Needs a connection of its own.
    public func waitForChange(in mailbox: String, timeout: TimeInterval = 25 * 60) async throws {
        try await locked {
            _ = try await self.select(mailbox)
            let tag = self.makeTag()
            try await self.transport.write(Data("\(tag) IDLE\r\n".utf8))
            waiting: while true {
                switch try await self.readResponse(timeout: timeout) {
                case .data(let v):
                    if let kind = v.dropFirst().first?.text?.uppercased(), ["EXISTS", "EXPUNGE", "FETCH"].contains(kind) { break waiting }
                case .status(_, let status, _, let text):
                    if status != "OK" { throw MailError.server(text) }
                case .continuation:
                    continue
                }
            }
            try await self.transport.write(Data("DONE\r\n".utf8))
            while true {
                if case .status(let t, _, _, _) = try await self.readResponse(), t == tag { return }
            }
        }
    }

    public var supportsIdle: Bool { capabilities.contains("IDLE") }

    // MARK: Plumbing

    private func locked<T>(_ body: @escaping () async throws -> T) async throws -> T {
        await lock.acquire()
        do {
            if isBroken { throw MailError.connectionClosed }
            let value = try await body()
            await lock.release()
            return value
        } catch {
            switch error {
            case MailError.server, MailError.authentication, MailError.missing: break
            default: isBroken = true
            }
            await lock.release()
            throw error
        }
    }

    private func inMailbox<T>(_ mailbox: String, _ body: @escaping () async throws -> T) async throws -> T {
        try await locked {
            if self.selected != mailbox { _ = try await self.select(mailbox) }
            return try await body()
        }
    }

    private func makeTag() -> String { nextTag += 1; return "A\(nextTag)" }

    private func run(_ parts: [Part], continuation: String? = nil) async throws -> Result {
        let tag = makeTag()
        var out = Data("\(tag) ".utf8)
        var result = Result()
        for part in parts {
            switch part {
            case .text(let s):
                out.append(Data(s.utf8))
            case .literal(let d):
                out.append(Data("{\(d.count)}\r\n".utf8))
                try await transport.write(out)
                try await awaitContinuation(tag: tag, into: &result)
                out = d
            }
        }
        out.append(Data("\r\n".utf8))
        try await transport.write(out)
        if let continuation {
            try await awaitContinuation(tag: tag, into: &result)
            try await transport.write(Data((continuation + "\r\n").utf8))
        }
        while true {
            switch try await readResponse() {
            case .data(let v): result.data.append(v)
            case .continuation:
                // An error challenge during sign-in: answer with an empty line to get the final status.
                try await transport.write(Data("\r\n".utf8))
            case .status(let t, let status, let code, let text):
                if let code { result.codes.append(code); noteCapabilities(code: code) }
                guard t == tag else {
                    if status == "BYE", !(parts.first.map { if case .text("LOGOUT") = $0 { true } else { false } } ?? false) {
                        throw MailError.connectionClosed
                    }
                    continue
                }
                guard status == "OK" else { throw MailError.server(text) }
                result.text = text
                return result
            }
        }
    }

    private func awaitContinuation(tag: String, into result: inout Result) async throws {
        while true {
            switch try await readResponse() {
            case .continuation: return
            case .data(let v): result.data.append(v)
            case .status(let t, _, let code, let text):
                if let code { result.codes.append(code) }
                if t == tag { throw MailError.server(text) }
            }
        }
    }

    private func readResponse(timeout: TimeInterval = 90) async throws -> IMAPResponse {
        while true {
            if let n = IMAPParser.responseLength(in: buffer) {
                let response = Array(buffer[0..<n])
                buffer.removeFirst(n)
                return try IMAPParser.parse(response)
            }
            buffer.append(contentsOf: try await transport.read(timeout: timeout))
        }
    }

    private func loadCapabilities() async throws {
        let r = try await run([.text("CAPABILITY")])
        for d in r.data where d.first?.text?.uppercased() == "CAPABILITY" {
            capabilities = Set(d.dropFirst().compactMap { $0.text?.uppercased() })
        }
    }

    private func noteCapabilities(code: String?) {
        guard let words = code?.split(separator: " "), words.first?.uppercased() == "CAPABILITY" else { return }
        capabilities = Set(words.dropFirst().map { $0.uppercased() })
    }

    /// Quoted string. Line breaks would end the command, so they are removed.
    public static func quote(_ s: String) -> String {
        "\"" + s.filter { !$0.isNewline && $0 != "\0" }
            .replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}
