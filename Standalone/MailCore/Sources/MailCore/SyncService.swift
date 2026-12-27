import Foundation

/// Keeps one account's local copy in step with its server.
public actor SyncService {
    public typealias MakeTransport = @Sendable (Account.Server) throws -> Transport
    /// Gets what to sign in with. `refused` is a token the server didn't take, if there is one.
    public typealias MakeCredential = @Sendable (_ resource: MicrosoftOAuth.Resource, _ refused: String?) async throws -> Credential

    public let account: Account
    private let store: MailStore
    private let credential: MakeCredential
    private let http: MicrosoftOAuth.HTTP
    private let makeTransport: MakeTransport
    private var client: IMAPClient?
    private var idleClient: IMAPClient?
    private let syncLock = AsyncLock()
    private let connectLock = AsyncLock()
    private var cycle = 0

    public static let initialDays = 90
    static let previewBytes = 24_576
    static let batch = 50
    static let inboxLimit = 2000

    public static let streamTransport: MakeTransport = { try StreamTransport(host: $0.host, port: $0.port, security: $0.security) }

    public init(account: Account, store: MailStore, credential: @escaping MakeCredential,
                makeTransport: @escaping MakeTransport = SyncService.streamTransport, http: @escaping MicrosoftOAuth.HTTP = MicrosoftOAuth.urlSession) {
        self.account = account; self.store = store; self.credential = credential; self.makeTransport = makeTransport; self.http = http
    }

    public init(account: Account, store: MailStore, password: @escaping @Sendable () throws -> String,
                makeTransport: @escaping MakeTransport = SyncService.streamTransport) {
        self.init(account: account, store: store, credential: { _, _ in .password(try password()) }, makeTransport: makeTransport)
    }

    // MARK: Connection

    /// Tries an account's settings without saving anything.
    public static func verify(_ account: Account, credential: @escaping MakeCredential, makeTransport: @escaping MakeTransport = SyncService.streamTransport) async throws {
        do {
            let c = try await signedIn(account, credential, makeTransport)
            // Microsoft can accept the sign-in and only then refuse the mailbox.
            do { _ = try await c.listMailboxes() } catch { c.close(); throw error }
            await c.logout()
        } catch let e as MailError where account.usesMicrosoft {
            throw MailError.missing("\(e.localizedDescription) Check that IMAP is allowed: in Outlook.com's settings under Mail > Forwarding and IMAP, or by your company's administrator.")
        }
        do {
            try await withFreshCredential(credential) { cred in
                try await SMTPClient(transport: makeTransport(account.smtp), security: account.smtp.security).verify(user: account.username, cred)
            }
        } catch let e as MailError where account.usesMicrosoft && e.isSMTPDisabled {
            _ = try await credential(.graph, nil)   // mail will go out this way instead
        }
    }

    /// Runs `body`, once more with a new token if the server refuses the first one. Passwords aren't tried twice.
    private static func withFreshCredential<T>(_ credential: MakeCredential, _ body: (Credential) async throws -> T) async throws -> T {
        let first = try await credential(.mail, nil)
        do { return try await body(first) } catch let e as MailError {
            guard case .authentication = e, !e.isSMTPDisabled, case .token(let refused) = first else { throw e }
            return try await body(try await credential(.mail, refused))
        }
    }

    private static func signedIn(_ account: Account, _ credential: MakeCredential, _ makeTransport: MakeTransport) async throws -> IMAPClient {
        try await withFreshCredential(credential) { cred in
            let c = IMAPClient(transport: try makeTransport(account.imap))
            do {
                try await c.connect(security: account.imap.security)
                try await c.login(user: account.username, cred)
            } catch { c.close(); throw error }
            return c
        }
    }

    private func newClient() async throws -> IMAPClient { try await Self.signedIn(account, credential, makeTransport) }

    private func listMailboxes(_ c: IMAPClient) async throws -> [MailboxInfo] {
        let boxes = try await c.listMailboxes()
        return account.usesMicrosoft ? boxes.filter { !Self.isExchangeFolder($0) } : boxes
    }

    /// Exchange also lists folders that hold no mail, such as the calendar.
    static func isExchangeFolder(_ box: MailboxInfo) -> Bool {
        let top = box.name.components(separatedBy: box.delimiter ?? "/")[0].lowercased()
        return box.role == nil && ["calendar", "contacts", "tasks", "notes", "journal", "outbox", "sync issues", "conversation history",
                                   "conversation action settings", "quick step settings", "rss feeds", "rss subscriptions"].contains(top)
    }

    private func connected() async throws -> IMAPClient {
        await connectLock.acquire()
        do {
            if let c = client, !c.isBroken { await connectLock.release(); return c }
            client?.close()
            let c = try await newClient()
            client = c
            let boxes = try await listMailboxes(c)
            store.updateState(account.id) { $0.mailboxes = boxes; $0.isGmail = c.isGmail }
            await connectLock.release()
            return c
        } catch {
            await connectLock.release()
            throw error
        }
    }

    public func disconnect() async {
        client?.close()
        client = nil
        idleClient?.close()
        idleClient = nil
    }

    /// Runs `body`, once more on a new connection if the old one turns out to be dead, as after sleep.
    private func withClient<T>(_ body: (IMAPClient) async throws -> T) async throws -> T {
        let reused = client.map { !$0.isBroken } ?? false
        let c = try await connected()
        do { return try await body(c) } catch {
            guard reused, c.isBroken, !Task.isCancelled else { throw error }
            return try await body(try await connected())
        }
    }

    /// For tests: cuts the connection without the service noticing.
    func breakConnection() { client?.close() }

    private func exclusively<T>(_ body: () async throws -> T) async throws -> T {
        await syncLock.acquire()
        do {
            let value = try await body()
            await syncLock.release()
            return value
        } catch {
            await syncLock.release()
            throw error
        }
    }

    /// If the server renumbered a mailbox, the UIDs we hold may now belong to other messages.
    private func numbersAreValid(_ c: IMAPClient, _ mailbox: String) async throws -> Bool {
        guard let known = store.state(account.id).sync[mailbox]?.uidValidity else { return true }
        return try await c.uidValidity(of: mailbox) == known
    }

    // MARK: Sync

    /// Sends local changes, then fetches the server's. Returns mail that is new in the Inbox.
    /// - full: check every folder now, not just the main ones.
    @discardableResult
    public func sync(full: Bool = false) async throws -> [MessageRecord] {
        try await exclusively { try await withClient { try await syncNow($0, full: full) } }
    }

    private func syncNow(_ c: IMAPClient, full: Bool) async throws -> [MessageRecord] {
        let refused = try await flush(c)
        let everything = full || cycle % 10 == 0
        cycle += 1
        var new: [MessageRecord] = []
        if c.isGmail, store.state(account.id).path(for: .all) == nil {
            throw MailError.missing("Gmail is hiding All Mail. In Gmail's settings, under Labels, turn on “Show in IMAP” for All Mail.")
        }
        for box in mailboxesToSync(everything: everything) {
            do {
                new += try await syncMailbox(c, box, checkFlags: everything)
            } catch MailError.server(let text) {
                // One unreadable folder shouldn't stop the rest. The Inbox is another matter.
                if box.role == .inbox || box.role == .all { throw MailError.server(text) }
            }
        }
        if let refused { throw refused }
        return new.filter { $0.isInInbox && !$0.seen }
    }

    /// On Gmail, All Mail holds every message with its labels, so the label folders needn't be read.
    private func mailboxesToSync(everything: Bool) -> [MailboxInfo] {
        let s = store.state(account.id)
        let boxes = s.mailboxes.filter(\.selectable)
        if s.isGmail { return boxes.filter { [.all, .trash, .junk].contains($0.role) } }
        return boxes.filter { $0.role != .all && $0.role != .flagged && $0.role != .important && ($0.role != nil || everything) }
            .sorted { ($0.role == .inbox ? 0 : 1) < ($1.role == .inbox ? 0 : 1) }
    }

    private func syncMailbox(_ c: IMAPClient, _ box: MailboxInfo, checkFlags: Bool) async throws -> [MessageRecord] {
        let status = try await c.status(of: box.path)
        var saved = store.state(account.id).sync[box.path]
        if let s = saved, s.uidValidity != status.uidValidity {
            store.resetMailbox(account.id, box.path)
            saved = nil
        }
        let isFirst = saved == nil
        var state = saved ?? MailboxSync(uidValidity: status.uidValidity, since: Date().addingTimeInterval(-Double(Self.initialDays) * 86_400))
        let modSeqSame = status.highestModSeq != nil && status.highestModSeq == state.highestModSeq
        if !isFirst, !checkFlags, modSeqSame, status.uidNext == state.uidNext, status.exists == state.exists { return [] }

        let known = store.knownUIDs(account.id, box.path)
        for chunk in Array(known).sorted().chunks(500) {
            let flags = try await c.fetchFlags(box.path, uids: chunk)
            store.applyFlags(flags, asked: chunk, accountID: account.id, mailbox: box)
        }

        var added: [MessageRecord] = []
        if isFirst || status.uidNext != state.uidNext || status.uidNext == 0 {
            let criteria = isFirst ? "SINCE \(MailDates.searchDay(state.since))" : "UID \(max(state.uidNext, 1)):*"
            // "n:*" always matches the last message, even one below n.
            var found = try await c.search(box.path, criteria).filter { isFirst || $0 >= state.uidNext }
            if isFirst {
                // Old mail that is still in the Inbox or flagged matters whatever its age.
                found += try await c.search(box.path, "FLAGGED")
                if box.role == .inbox { found += try await c.search(box.path, "ALL").suffix(Self.inboxLimit) }
                if box.role == .all { found += try await c.search(box.path, "X-GM-RAW \"in:inbox\"").suffix(Self.inboxLimit) }
                found = Array(Set(found))
            }
            added = try await fetchNew(c, box, found.filter { !known.contains($0) })
        }
        state.uidNext = status.uidNext
        state.exists = status.exists
        state.highestModSeq = status.highestModSeq
        store.updateState(account.id) { $0.sync[box.path] = state }
        return isFirst ? [] : added
    }

    /// Newest first, so the Inbox is useful before the whole download ends.
    private func fetchNew(_ c: IMAPClient, _ box: MailboxInfo, _ uids: [UInt32]) async throws -> [MessageRecord] {
        var added: [MessageRecord] = []
        for chunk in uids.sorted(by: >).chunks(Self.batch) {
            let fetched = try await c.fetch(box.path, uids: chunk, bodyLimit: Self.previewBytes)
            added += store.insert(fetched, accountID: account.id, mailbox: box)
        }
        return added
    }

    /// Goes back another 90 days in every folder.
    public func loadOlder() async throws {
        try await exclusively { try await withClient { try await loadOlder($0) } }
    }

    private func loadOlder(_ c: IMAPClient) async throws {
        for box in mailboxesToSync(everything: true) {
            guard var state = store.state(account.id).sync[box.path] else { continue }
            let since = state.since.addingTimeInterval(-Double(Self.initialDays) * 86_400)
            let found = try await c.search(box.path, "SINCE \(MailDates.searchDay(since)) BEFORE \(MailDates.searchDay(state.since.addingTimeInterval(86_400)))")
            let known = store.knownUIDs(account.id, box.path)
            _ = try await fetchNew(c, box, found.filter { !known.contains($0) })
            state = store.state(account.id).sync[box.path] ?? state
            state.since = since
            let s = state
            store.updateState(account.id) { $0.sync[box.path] = s }
        }
    }

    /// Searches the whole account on the server and downloads what isn't here yet. Returns the rows that match.
    @discardableResult
    public func search(_ text: String, limit: Int = 100) async throws -> Set<String> {
        try await exclusively { try await withClient { try await search($0, text, limit) } }
    }

    private func search(_ c: IMAPClient, _ text: String, _ limit: Int) async throws -> Set<String> {
        var rows = Set<String>()
        // Some servers refuse CHARSET, so it's sent only when needed.
        let charset = text.utf8.allSatisfy { $0 < 128 } ? "" : "CHARSET UTF-8 "
        for box in mailboxesToSync(everything: true) {
            // A literal carries any characters.
            let criteria: [IMAPClient.Part] = c.isGmail
                ? [.text(charset + "X-GM-RAW "), .literal(Data(text.utf8))]
                : [.text(charset + "TEXT "), .literal(Data(text.utf8))]
            let found = try await c.search(box.path, criteria)
            let known = store.knownUIDs(account.id, box.path)
            _ = try await fetchNew(c, box, Array(found.filter { !known.contains($0) }.sorted(by: >).prefix(limit)))
            rows.formUnion(store.rows(account.id, box.path, uids: found))
        }
        return rows
    }

    /// Downloads the whole message unless it's here already.
    public func loadBody(_ id: String) async throws -> Data {
        if let d = store.body(of: id) { return d }
        let data = try await withClient { c in
            guard let m = store.message(id) else { throw MailError.missing("The message is no longer available.") }
            guard try await numbersAreValid(c, m.mailbox),
                  let data = try await c.fetch(m.mailbox, uids: [m.uid], bodyLimit: nil).first?.body else {
                throw MailError.missing("The message is no longer on the server.")
            }
            return data
        }
        store.saveBody(data, of: id)
        return data
    }

    /// Returns when the Inbox changes, on a connection of its own.
    public func waitForInboxChange() async throws {
        // Kept between calls: signing in again after every change would run into servers' limits.
        let c: IMAPClient
        if let old = idleClient, !old.isBroken { c = old } else {
            idleClient?.close()
            c = try await newClient()
            idleClient = c
        }
        guard c.supportsIdle else { throw MailError.missing("IDLE isn't supported.") }
        do {
            try await withTaskCancellationHandler { try await c.waitForChange(in: "INBOX") } onCancel: { c.close() }
        } catch let e as URLError where e.code == .timedOut {
            c.close()   // a quiet Inbox, not a failure: start over with a new connection
            idleClient = nil
        }
    }

    // MARK: Sending local changes

    /// Returns the last change the server refused, if any. Connection failures throw, and the ops stay queued.
    private func flush(_ c: IMAPClient) async throws -> Error? {
        var refused: Error?
        while let first = store.ops(for: account.id).first {
            guard let head = store.message(first.messageRow) else { store.finishOps([first.seq]); continue }
            guard try await numbersAreValid(c, head.mailbox) else {
                // Acting on these numbers could hit the wrong mail. Dropping the rows drops their ops too.
                store.resetMailbox(account.id, head.mailbox)
                store.updateState(account.id) { $0.sync[head.mailbox] = nil }
                continue
            }
            // Neighbouring ops that do the same thing in one mailbox go out as one command.
            var group: [(op: PendingOp, message: MessageRecord)] = []
            var rows = Set<String>()
            for op in store.ops(for: account.id) {
                guard op.action == first.action, let m = store.message(op.messageRow), m.mailbox == head.mailbox,
                      group.count < 200, rows.insert(m.id).inserted else { break }
                group.append((op, m))
            }
            do {
                try await perform(first.action, on: group.map(\.message), from: head.mailbox, c)
            } catch MailError.server(let text) {
                refused = MailError.server(text)
            } catch let e as MailError where e.isMissing {
                refused = e
            }
            store.finishOps(group.map(\.op.seq))
            if refused != nil {
                // Show what the server really has: forget the checkpoint, so flags are read again.
                store.updateState(account.id) { $0.sync[head.mailbox]?.highestModSeq = nil }
            }
        }
        return refused
    }

    private func perform(_ action: PendingOp.Action, on messages: [MessageRecord], from mailbox: String, _ c: IMAPClient) async throws {
        let uids = messages.map(\.uid)
        switch action {
        case .flag(let flag, let on):
            try await c.setFlag(mailbox, uids: uids, flag: flag, on: on)
        case .gmailLabel(let label, let on):
            try await c.setGmailLabel(mailbox, uids: uids, label: label, on: on)
        case .moveToRole(let role):
            var path = store.state(account.id).path(for: role)
            if path == nil, role == .archive {
                try await c.createMailbox("Archive")
                let boxes = try await listMailboxes(c)
                store.updateState(account.id) { $0.mailboxes = boxes }
                path = store.state(account.id).path(for: role)
            }
            guard let path else { throw MailError.missing("This account has no \(role.rawValue) folder.") }
            try await move(messages, from: mailbox, to: path, c)
        case .moveToPath(let path):
            try await move(messages, from: mailbox, to: path, c)
        }
    }

    private func move(_ messages: [MessageRecord], from: String, to: String, _ c: IMAPClient) async throws {
        guard from != to else { return }
        let map = try await c.move(from, uids: messages.map(\.uid), to: to)
        for m in messages {
            var uid = map[m.uid]
            if uid == nil, !m.messageID.isEmpty {
                uid = try await c.search(to, "HEADER Message-ID \(IMAPClient.quote("<\(m.messageID)>"))").max()
            }
            store.moved(m.id, to: to, uid: uid)
        }
    }

    // MARK: Sending mail

    public func send(_ message: OutgoingMessage, replyingTo: String? = nil, replacingDraft: String? = nil) async throws {
        let data = message.encoded()
        do {
            try await Self.withFreshCredential(credential) { cred in
                try await SMTPClient(transport: try makeTransport(account.smtp), security: account.smtp.security)
                    .send(data, from: account.address.email, to: message.recipients.map(\.email), user: account.username, cred)
            }
        } catch let e as MailError where account.usesMicrosoft && e.isSMTPDisabled {
            // Refused while signing in, so nothing has gone out yet.
            guard case .token(let token) = try await credential(.graph, nil) else { throw e }
            try await GraphSender(http: http).send(message.encoded(includeBcc: true), token: token)
        }
        // The mail is out. Nothing below may look like a failed send, or it would be sent twice.
        if let replyingTo { store.setAnswered(replyingTo) }
        if let replacingDraft { store.trash([replacingDraft]) }
        // Gmail and Microsoft file sent mail themselves.
        if !account.usesMicrosoft, let c = try? await connected(), !c.isGmail, let sent = store.state(account.id).path(for: .sent) {
            try? await c.append(data, to: sent, flags: ["\\Seen"])
        }
    }

    public func saveDraft(_ message: OutgoingMessage, replacing old: String? = nil) async throws {
        let c = try await connected()
        guard let drafts = store.state(account.id).path(for: .drafts) else { throw MailError.missing("This account has no Drafts folder.") }
        try await c.append(message.encoded(includeBcc: true), to: drafts, flags: ["\\Draft", "\\Seen"])
        if let old { store.trash([old]) }
    }

    /// Creates a label (Gmail) or folder.
    public func createLabel(_ name: String) async throws {
        let c = try await connected()
        try await c.createMailbox(ModifiedUTF7.encode(name))
        let boxes = try await listMailboxes(c)
        store.updateState(account.id) { $0.mailboxes = boxes }
    }
}

extension MailError {
    var isMissing: Bool { if case .missing = self { true } else { false } }
    /// Microsoft turns SMTP off for new Outlook.com mailboxes, and many companies do too.
    var isSMTPDisabled: Bool {
        if case .authentication(let s) = self { s.localizedCaseInsensitiveContains("SmtpClientAuthentication is disabled") } else { false }
    }
}

extension Array {
    func chunks(_ size: Int) -> [[Element]] {
        stride(from: 0, to: count, by: size).map { Array(self[$0..<Swift.min($0 + size, count)]) }
    }
}
