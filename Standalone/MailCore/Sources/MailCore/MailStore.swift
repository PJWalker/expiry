import Foundation
import SQLite3

/// A change the server hasn't confirmed yet. Ops survive a restart and are sent in order.
public struct PendingOp: Codable, Hashable, Sendable {
    public enum Action: Codable, Hashable, Sendable {
        case flag(String, Bool)
        case gmailLabel(String, Bool)
        case moveToRole(MailboxInfo.Role)
        case moveToPath(String)
    }
    public var seq: Int64 = 0
    public var accountID: String
    public var messageRow: String
    public var action: Action
}

public struct MailboxSync: Codable, Hashable, Sendable {
    public var uidValidity: UInt32
    public var uidNext: UInt32 = 0
    public var exists = 0
    public var highestModSeq: UInt64?
    /// Mail older than this hasn't been downloaded.
    public var since: Date
}

public struct AccountState: Codable, Hashable, Sendable {
    public var isGmail = false
    public var mailboxes: [MailboxInfo] = []
    public var sync: [String: MailboxSync] = [:]

    public func path(for role: MailboxInfo.Role) -> String? { mailboxes.first { $0.role == role }?.path }
}

/// The local copy of the mail. Everything is kept in memory and written through to SQLite.
/// User actions change it at once and queue an op for the server.
public final class MailStore: @unchecked Sendable {
    private let lock = NSRecursiveLock()
    private let db: Database
    private let bodies: URL
    private var byID: [String: MessageRecord] = [:]
    private var byLocation: [String: String] = [:]       // account|mailbox|uid -> row id
    private var threadOf: [String: String] = [:]         // account|Message-ID -> thread key
    private var opsBySeq: [Int64: PendingOp] = [:]
    private var states: [String: AccountState] = [:]
    private var _accounts: [Account] = []
    private var _rules: [Rule] = []
    private var _unsubscribed: [String: Date] = [:]
    private var changeHandler: (@Sendable () -> Void)?
    public var loggingEnabled = true

    public init(directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        bodies = directory.appendingPathComponent("bodies", isDirectory: true)
        try FileManager.default.createDirectory(at: bodies, withIntermediateDirectories: true)
        db = try Database(path: directory.appendingPathComponent("mail.sqlite").path)
        try db.execute("""
        CREATE TABLE IF NOT EXISTS messages(id TEXT PRIMARY KEY, json BLOB NOT NULL);
        CREATE TABLE IF NOT EXISTS ops(id INTEGER PRIMARY KEY AUTOINCREMENT, json BLOB NOT NULL);
        CREATE TABLE IF NOT EXISTS kv(id TEXT PRIMARY KEY, json BLOB NOT NULL);
        CREATE TABLE IF NOT EXISTS outbox(id TEXT PRIMARY KEY, json BLOB NOT NULL);
        CREATE TABLE IF NOT EXISTS log(id INTEGER PRIMARY KEY AUTOINCREMENT, json BLOB NOT NULL);
        """)
        _accounts = db.value("accounts") ?? []
        _rules = db.value("rules") ?? []
        _unsubscribed = db.value("unsubscribed") ?? [:]
        states = db.value("states") ?? [:]
        for (_, m) in db.rows("messages", as: MessageRecord.self) { index(m) }
        for (seq, var op) in db.rows("ops", as: PendingOp.self) { op.seq = Int64(seq) ?? 0; opsBySeq[op.seq] = op }
    }

    public func onChange(_ handler: (@Sendable () -> Void)?) { sync { changeHandler = handler } }

    private func sync<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock(); defer { lock.unlock() }
        return try body()
    }

    private func changed() { changeHandler?() }

    // MARK: Settings

    public var accounts: [Account] { sync { _accounts } }
    public var rules: [Rule] {
        get { sync { _rules } }
        set { sync { _rules = newValue; db.set("rules", newValue) }; changed() }
    }

    /// Signatures and templates.
    public var writing: WritingSettings {
        get { sync { db.value("writing") ?? WritingSettings() } }
        set { sync { db.set("writing", newValue) } }
    }

    // MARK: Messages waiting to be sent. `Outbox` decides when they go.

    func outbox() -> [QueuedMessage] { sync { db.rows("outbox", as: QueuedMessage.self).map(\.1) } }
    /// Returns false if it couldn't be stored, e.g. because the disk is full.
    func saveToOutbox(_ m: QueuedMessage) -> Bool { sync { db.put("outbox", id: m.id.uuidString, m) } }
    func removeFromOutbox(_ id: UUID) { sync { db.delete("outbox", id: id.uuidString) } }

    public func saveAccount(_ a: Account) {
        sync {
            if let i = _accounts.firstIndex(where: { $0.id == a.id }) { _accounts[i] = a } else { _accounts.append(a) }
            db.set("accounts", _accounts)
        }
        changed()
    }

    /// Forgets the account and its local mail. The server isn't touched.
    public func removeAccount(_ id: String) {
        sync {
            _accounts.removeAll { $0.id == id }
            db.set("accounts", _accounts)
            states[id] = nil
            db.set("states", states)
            db.transaction {
                for op in opsBySeq.values where op.accountID == id { dropOp(op.seq) }
                for m in byID.values where m.accountID == id { drop(m) }
            }
        }
        changed()
    }

    public func state(_ accountID: String) -> AccountState { sync { states[accountID] ?? AccountState() } }

    public func updateState(_ accountID: String, _ change: (inout AccountState) -> Void) {
        let didChange = sync { () -> Bool in
            guard _accounts.contains(where: { $0.id == accountID }) else { return false }
            let old = states[accountID] ?? AccountState()
            var new = old
            change(&new)
            guard new != old || states[accountID] == nil else { return false }
            states[accountID] = new
            db.set("states", states)
            return true
        }
        if didChange { changed() }
    }

    // MARK: Reading

    public func allMessages() -> [MessageRecord] { sync { Array(byID.values) } }
    public func messages(where test: (MessageRecord) -> Bool) -> [MessageRecord] { sync { byID.values.filter(test) } }
    public func message(_ id: String) -> MessageRecord? { sync { byID[id] } }

    private func bodyURL(_ id: String, complete: Bool) -> URL { bodies.appendingPathComponent(id + (complete ? ".eml" : ".part")) }

    /// The complete raw message, if it has been downloaded.
    public func body(of id: String) -> Data? { try? Data(contentsOf: bodyURL(id, complete: true)) }

    public func saveBody(_ data: Data, of id: String, complete: Bool = true) {
        try? data.write(to: bodyURL(id, complete: complete), options: .atomic)
        guard complete else { return }
        try? FileManager.default.removeItem(at: bodyURL(id, complete: false))
        let attachments = !MIMEPart.parse(data).content.attachments.isEmpty
        update(where: { $0.id == id && $0.hasAttachments != attachments }) { $0.hasAttachments = attachments }
    }

    /// Text for the on-device model: from the whole message if it's here, else from its first part.
    public func text(of m: MessageRecord, limit: Int = 3000) -> String {
        part(of: m).map { String(PlainText.extract($0).prefix(limit)) } ?? m.snippet
    }

    /// The parsed message, or as much of it as has been downloaded.
    public func part(of m: MessageRecord) -> MIMEPart? {
        (body(of: m.id) ?? (try? Data(contentsOf: bodyURL(m.id, complete: false)))).map { MIMEPart.parse($0) }
    }

    /// Whom the user has written to, and the conversations they have written in (as account|thread).
    func writtenTo() -> (people: Set<String>, conversations: Set<String>) {
        var people = Set<String>(), conversations = Set<String>()
        // By label, not by sender: spam often claims to be from the user.
        for m in messages(where: { $0.labels.contains(Label.sent) && !$0.labels.contains(Label.drafts) }) {
            conversations.insert(m.accountID + "|" + m.threadKey)
            people.formUnion((m.to + m.cc).map { $0.email.lowercased() })
        }
        return (people, conversations)
    }

    // MARK: Changing messages

    /// Local change only: nothing is sent to the server.
    public func update(where test: (MessageRecord) -> Bool, now: Date = Date(), _ change: (inout MessageRecord) -> Void) {
        let didChange = sync { () -> Bool in
            var any = false
            db.transaction {
                for old in byID.values.filter(test) {
                    var m = old
                    change(&m)
                    // E.g. a flag was removed: don't let a long-past date archive it on the spot.
                    if old.isHandled, !m.isHandled { m.expiry?.giveGrace(now: now) }
                    guard m != old else { continue }
                    save(m, replacing: old)
                    any = true
                }
            }
            return any
        }
        if didChange { changed() }
    }

    private func locationKey(_ m: MessageRecord) -> String { "\(m.accountID)|\(m.mailbox)|\(m.uid)" }

    private func index(_ m: MessageRecord) {
        byID[m.id] = m
        byLocation[locationKey(m)] = m.id
        for ref in m.references + [m.messageID] where !ref.isEmpty { threadOf[m.accountID + "|" + ref] = m.threadKey }
    }

    private func save(_ m: MessageRecord, replacing old: MessageRecord?) {
        if let old, byLocation[locationKey(old)] == old.id { byLocation[locationKey(old)] = nil }
        index(m)
        db.put("messages", id: m.id, m)
    }

    private func drop(_ m: MessageRecord) {
        byID[m.id] = nil
        if byLocation[locationKey(m)] == m.id { byLocation[locationKey(m)] = nil }
        db.delete("messages", id: m.id)
        for op in opsBySeq.values where op.messageRow == m.id { dropOp(op.seq) }
        for complete in [true, false] { try? FileManager.default.removeItem(at: bodyURL(m.id, complete: complete)) }
    }

    // MARK: From the server

    public func knownUIDs(_ accountID: String, _ mailbox: String) -> Set<UInt32> {
        sync { Set(byID.values.lazy.filter { $0.accountID == accountID && $0.mailbox == mailbox }.map(\.uid)) }
    }

    public func rows(_ accountID: String, _ mailbox: String, uids: [UInt32]) -> [String] {
        sync { uids.compactMap { byLocation["\(accountID)|\(mailbox)|\($0)"] } }
    }

    /// Adds newly fetched messages. Returns the ones that weren't known.
    @discardableResult
    public func insert(_ fetched: [FetchedMessage], accountID: String, mailbox: MailboxInfo) -> [MessageRecord] {
        let added = sync { () -> [MessageRecord] in
            var added: [MessageRecord] = []
            // The account may have been removed while this was on its way.
            guard _accounts.contains(where: { $0.id == accountID }) else { return [] }
            let snoozed = byID.values.filter { $0.accountID == accountID && $0.snoozedUntil != nil }.map(\.id)
            db.transaction {
                for f in fetched where !f.flags.contains("\\deleted") {
                    guard let raw = f.body, byLocation["\(accountID)|\(mailbox.path)|\(f.uid)"] == nil else { continue }
                    let part = MIMEPart.parse(raw)
                    var m = Self.record(from: part, fetched: f, accountID: accountID, mailbox: mailbox)
                    m.threadKey = threadKey(for: m, gmail: f.gmailThreadID)
                    save(m, replacing: nil)
                    saveRaw(raw, id: m.id, complete: f.size.map { raw.count >= $0 } ?? false)
                    added.append(m)
                    // An answer brings its snoozed conversation back, as in Gmail.
                    guard m.isInInbox else { continue }
                    for old in snoozed.compactMap({ byID[$0] }) where old.threadKey == m.threadKey && old.received < m.received && old.snoozedUntil != nil {
                        var awake = old
                        awake.snoozedUntil = nil
                        if !awake.isHandled { awake.expiry?.giveGrace(now: Date()) }
                        save(awake, replacing: old)
                    }
                }
            }
            return added
        }
        if !added.isEmpty { changed() }
        return added
    }

    private func saveRaw(_ raw: Data, id: String, complete: Bool) {
        try? raw.write(to: bodyURL(id, complete: complete), options: .atomic)
    }

    static func record(from part: MIMEPart, fetched f: FetchedMessage, accountID: String, mailbox: MailboxInfo) -> MessageRecord {
        func ids(_ name: String) -> [String] {
            let s = part.header(name) ?? ""
            return s.split(whereSeparator: { "<> \t,".contains($0) }).map(String.init).filter { $0.contains("@") }
        }
        let from = Address.parseList(part.header("From") ?? "").first ?? Address(email: "unknown")
        let received = f.internalDate ?? part.header("Date").flatMap(MailDates.header) ?? Date()
        var m = MessageRecord(accountID: accountID, mailbox: mailbox.path, uid: f.uid,
                              messageID: (part.header("Message-ID") ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "<> \t")),
                              from: from, subject: EncodedWord.decode(part.header("Subject") ?? ""), received: received,
                              labels: labels(f, mailbox))
        var refs = ids("References")
        for r in ids("In-Reply-To") where !refs.contains(r) { refs.append(r) }
        m.references = refs
        m.replyTo = Address.parseList(part.header("Reply-To") ?? "")
        m.to = Address.parseList(part.header("To") ?? "")
        m.cc = Address.parseList(part.header("Cc") ?? "")
        m.snippet = PlainText.snippet(PlainText.extract(part))
        m.hasAttachments = !part.content.attachments.isEmpty
        m.seen = f.flags.contains("\\seen")
        m.flagged = f.flags.contains("\\flagged")
        m.answered = f.flags.contains("\\answered")
        return m
    }

    private static func labels(_ f: FetchedMessage, _ box: MailboxInfo) -> Set<String> {
        // Gmail reports labels only for All Mail; Trash and Spam stand on their own.
        if box.role == .all { return Set((f.gmailLabels ?? []).map(Label.canonical(gmail:))) }
        return [Label.of(box)]
    }

    /// Gmail supplies thread ids. Elsewhere, messages that share any Message-ID reference belong together.
    private func threadKey(for m: MessageRecord, gmail: String?) -> String {
        if let gmail { return "gm:" + gmail }
        let ids = (m.references + [m.messageID]).filter { !$0.isEmpty }
        let keys = Set(ids.compactMap { threadOf[m.accountID + "|" + $0] })
        guard let key = keys.min() else { return ids.isEmpty ? "row:" + m.id : "mid:" + ids[0] }
        // This message links conversations that looked separate so far.
        if keys.count > 1 {
            for var other in byID.values where other.accountID == m.accountID && keys.contains(other.threadKey) && other.threadKey != key {
                other.threadKey = key
                save(other, replacing: other)
            }
        }
        return key
    }

    /// Applies current flags for `asked` messages. Ones the server no longer has are removed.
    /// Messages with unsent changes are left alone, so the user's action isn't undone on screen.
    public func applyFlags(_ fetched: [FetchedMessage], asked: [UInt32], accountID: String, mailbox: MailboxInfo) {
        let didChange = sync { () -> Bool in
            let busy = Set(opsBySeq.values.map(\.messageRow))
            let current = Dictionary(fetched.map { ($0.uid, $0) }, uniquingKeysWith: { a, _ in a })
            var any = false
            db.transaction {
                for uid in asked {
                    guard let id = byLocation["\(accountID)|\(mailbox.path)|\(uid)"], let old = byID[id], !busy.contains(id) else { continue }
                    guard let f = current[uid], !f.flags.contains("\\deleted") else { drop(old); any = true; continue }
                    var m = old
                    m.seen = f.flags.contains("\\seen")
                    m.flagged = f.flags.contains("\\flagged")
                    m.answered = f.flags.contains("\\answered")
                    if mailbox.role != .all || f.gmailLabels != nil { m.labels = Self.labels(f, mailbox) }
                    if m.isInInbox {
                        // Moved back with another app: as much a decision to keep it as doing so here.
                        if !old.isInInbox, old.expiredAt != nil {
                            m.expiry?.set(.needsAttention, source: .user, received: m.received)
                            m.expiry?.reason = nil
                        }
                        m.expiredAt = nil
                    } else {
                        m.snoozedUntil = nil
                        m.returnedAt = nil
                    }
                    if old.isHandled, !m.isHandled { m.expiry?.giveGrace(now: Date()) }
                    if m != old { save(m, replacing: old); any = true }
                }
            }
            return any
        }
        if didChange { changed() }
    }

    /// The server renumbered the mailbox, so all UIDs we know are meaningless.
    public func resetMailbox(_ accountID: String, _ path: String) {
        sync {
            db.transaction { for m in byID.values where m.accountID == accountID && m.mailbox == path { drop(m) } }
        }
        changed()
    }

    // MARK: Pending ops

    public func ops(for accountID: String) -> [PendingOp] {
        sync { opsBySeq.values.filter { $0.accountID == accountID }.sorted { $0.seq < $1.seq } }
    }

    public func finishOps(_ seqs: [Int64]) { sync { db.transaction { seqs.forEach(dropOp) } } }

    private func dropOp(_ seq: Int64) {
        opsBySeq[seq] = nil
        db.delete("ops", id: String(seq))
    }

    private func enqueue(_ m: MessageRecord, _ action: PendingOp.Action) {
        var op = PendingOp(accountID: m.accountID, messageRow: m.id, action: action)
        op.seq = db.append("ops", op)
        opsBySeq[op.seq] = op
    }

    /// The server moved a message. With no new UID known, the row is dropped and the next sync finds it again.
    public func moved(_ id: String, to mailbox: String, uid: UInt32?) {
        sync {
            guard let old = byID[id] else { return }
            guard let uid else { return drop(old) }
            // A sync may have picked it up at its new place already. Keep our row: it has the expiry state.
            if let twin = byLocation["\(old.accountID)|\(mailbox)|\(uid)"], twin != id, let t = byID[twin] { drop(t) }
            var m = old
            m.mailbox = mailbox
            m.uid = uid
            save(m, replacing: old)
        }
        changed()
    }

    // MARK: User actions

    private func act(_ ids: [String], now: Date = Date(), _ change: (inout MessageRecord, _ gmail: Bool) -> [PendingOp.Action]) {
        sync {
            db.transaction {
                for id in ids {
                    guard let old = byID[id] else { continue }
                    var m = old
                    let actions = change(&m, states[old.accountID]?.isGmail ?? false)
                    if !m.isInInbox { m.snoozedUntil = nil; m.returnedAt = nil }
                    if old.isHandled, !m.isHandled { m.expiry?.giveGrace(now: now) }
                    if m != old { save(m, replacing: old) }
                    for a in actions { enqueue(m, a) }
                }
            }
        }
        changed()
    }

    public func archive(_ ids: [String], expiredAt: Date? = nil) {
        act(ids) { m, gmail in
            guard m.isInInbox else { return [] }
            m.expiredAt = expiredAt
            m.labels.remove(Label.inbox)
            if gmail { return [.gmailLabel(Label.inbox, false)] }
            m.labels = [Label.archive]
            return [.moveToRole(.archive)]
        }
    }

    /// Bringing a message back is a decision to keep it.
    public func moveToInbox(_ ids: [String]) {
        act(ids) { m, gmail in
            m.snoozedUntil = nil
            guard !m.isInInbox else { return [] }
            let wasHidden = m.isHidden
            m.expiredAt = nil
            if m.expiry != nil { m.expiry?.set(.needsAttention, source: .user, received: m.received); m.expiry?.reason = nil }
            if gmail {
                if wasHidden { m.labels = [] }
                m.labels.insert(Label.inbox)
                return (wasHidden ? [.moveToRole(.all)] : []) + [.gmailLabel(Label.inbox, true)]
            }
            m.labels = [Label.inbox]
            return [.moveToRole(.inbox)]
        }
    }

    public func trash(_ ids: [String]) { moveOut(ids, Label.trash, .trash) }
    public func junk(_ ids: [String]) { moveOut(ids, Label.junk, .junk) }

    private func moveOut(_ ids: [String], _ label: String, _ role: MailboxInfo.Role) {
        act(ids) { m, _ in
            guard !m.labels.contains(label) else { return [] }
            m.labels = [label]
            return [.moveToRole(role)]
        }
    }

    public func setSeen(_ ids: [String], _ on: Bool) {
        act(ids) { m, _ in
            guard m.seen != on else { return [] }
            m.seen = on
            return [.flag("\\Seen", on)]
        }
    }

    public func setFlagged(_ ids: [String], _ on: Bool, now: Date = Date()) {
        act(ids, now: now) { m, _ in
            guard m.flagged != on else { return [] }
            m.flagged = on
            return [.flag("\\Flagged", on)]
        }
    }

    public func setAnswered(_ id: String) {
        act([id]) { m, _ in
            guard !m.answered else { return [] }
            m.answered = true
            return [.flag("\\Answered", true)]
        }
    }

    /// Gmail only: elsewhere a message can't carry several labels.
    public func setLabel(_ ids: [String], _ label: String, _ on: Bool) {
        act(ids) { m, gmail in
            guard gmail, !m.isHidden, m.labels.contains(label) != on else { return [] }
            if on { m.labels.insert(label) } else { m.labels.remove(label) }
            return [.gmailLabel(label, on)]
        }
    }

    /// Gmail's "Move to": adds the label and leaves the Inbox. Elsewhere, moves to that folder.
    public func move(_ ids: [String], toLabel label: String) {
        act(ids) { m, gmail in
            if gmail {
                guard !m.isHidden else { return [] }
                var actions: [PendingOp.Action] = []
                if m.labels.insert(label).inserted { actions.append(.gmailLabel(label, true)) }
                if m.labels.remove(Label.inbox) != nil { actions.append(.gmailLabel(Label.inbox, false)) }
                return actions
            }
            guard let box = states[m.accountID]?.mailboxes.first(where: { Label.of($0) == label }), !m.labels.contains(label) else { return [] }
            m.labels = [label]
            return [.moveToPath(box.path)]
        }
    }

    public func setDue(_ ids: [String], _ due: Date?, now: Date = Date()) {
        update(where: { ids.contains($0.id) }, now: now) { $0.due = due }
    }

    /// Hides Inbox mail until `until`, or shows it again if that is nil.
    public func setSnooze(_ ids: [String], _ until: Date?, now: Date = Date()) {
        update(where: { ids.contains($0.id) && $0.isInInbox }, now: now) { $0.snoozedUntil = until; $0.returnedAt = nil }
    }

    /// Brings back mail whose time has come. The newest message of each conversation returns unread, at the top of the list.
    /// Returns those.
    public func wakeSnoozed(now: Date = Date()) -> [MessageRecord] {
        let ready = messages { ($0.snoozedUntil ?? .distantFuture) <= now }
        guard !ready.isEmpty else { return [] }
        let newest = Set(Dictionary(grouping: ready, by: { $0.accountID + "|" + $0.threadKey }).values.compactMap { $0.max { $0.received < $1.received }?.id })
        act(ready.map(\.id), now: now) { m, _ in
            m.snoozedUntil = nil
            guard newest.contains(m.id) else { return [] }
            m.returnedAt = now
            guard m.seen else { return [] }
            m.seen = false
            return [.flag("\\Seen", false)]
        }
        return newest.compactMap(message).sorted { $0.received > $1.received }
    }

    /// The user's own decision about how long messages matter.
    public func overrideExpiry(_ ids: [String], _ category: Expiry.Category, until: Date? = nil, now: Date = Date()) {
        update(where: { ids.contains($0.id) }, now: now) { m in
            var e = m.expiry ?? Expiry()
            e.set(category, source: category == .unassessed ? .model : .user, received: m.received, until: until)
            e.reason = nil
            e.giveGrace(now: now)
            m.expiry = e
        }
        for id in ids { if let m = message(id) { log(.overridden, m, detail: nil, at: now) } }
    }

    /// Creates, changes or removes (nil outcome, default supersede) the rule for one sender.
    /// Sender rules go first, so they beat broader ones.
    public func setSenderRule(_ address: String, outcome: Rule.Outcome?, days: Int = 7, supersede: Rule.Supersede = .assess) {
        var all = rules
        let a = address.lowercased()
        all.removeAll { $0.sender == a }
        if outcome != nil || supersede != .assess {
            var r = Rule(field: .from, op: .equals, value: a, outcome: outcome ?? .assess)
            r.days = days
            r.supersede = supersede
            all.insert(r, at: 0)
        }
        rules = all
    }

    /// Undo: puts messages back as they were in `snapshot`, on the server too.
    public func restore(_ snapshot: [MessageRecord]) {
        let before = Dictionary(snapshot.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        act(snapshot.map(\.id)) { m, gmail in
            guard let old = before[m.id] else { return [] }
            var actions: [PendingOp.Action] = []
            if gmail {
                if m.isHidden != old.isHidden || (m.isHidden && m.labels != old.labels) {
                    actions.append(.moveToPath(old.mailbox))
                }
                if !old.isHidden {
                    let mine = { (l: String) in l == Label.inbox || Label.isUser(l) }
                    let was: Set<String> = old.labels.filter(mine)
                    let isNow: Set<String> = m.isHidden ? [] : m.labels.filter(mine)
                    actions += was.subtracting(isNow).sorted().map { PendingOp.Action.gmailLabel($0, true) }
                    actions += isNow.subtracting(was).sorted().map { PendingOp.Action.gmailLabel($0, false) }
                }
            } else if m.labels != old.labels {
                actions.append(.moveToPath(old.mailbox))
            }
            if m.seen != old.seen { actions.append(.flag("\\Seen", old.seen)) }
            if m.flagged != old.flagged { actions.append(.flag("\\Flagged", old.flagged)) }
            m.labels = old.labels; m.seen = old.seen; m.flagged = old.flagged
            m.due = old.due; m.expiry = old.expiry; m.expiredAt = old.expiredAt
            m.snoozedUntil = old.snoozedUntil; m.returnedAt = old.returnedAt
            return actions
        }
    }

    // MARK: Unsubscribing

    /// When the user unsubscribed from each sender, by address.
    public var unsubscribed: [String: Date] { sync { _unsubscribed } }

    public func setUnsubscribed(_ address: String, at date: Date = Date()) {
        sync {
            _unsubscribed[address.lowercased()] = date
            db.set("unsubscribed", _unsubscribed)
        }
        changed()
    }

    /// How many of a sender's messages have expired, among those on this Mac.
    public func expiredCount(from address: String) -> Int {
        let a = address.lowercased()
        return messages { $0.expiredAt != nil && !$0.isInInbox && $0.from.email.lowercased() == a }.count
    }

    // MARK: Log

    func log(_ event: LogEntry.Event, _ m: MessageRecord, detail: String?, at date: Date) {
        guard loggingEnabled else { return }
        let e = LogEntry(date: date, event: event, subject: m.subject, from: m.from.full,
                         category: m.expiry?.category, archiveAt: m.expiry?.archiveAt, detail: detail)
        sync { _ = db.append("log", e) }
    }

    /// Newest first.
    public func logEntries(limit: Int = 2000) -> [LogEntry] {
        sync { db.rows("log", as: LogEntry.self, suffix: "ORDER BY id DESC LIMIT \(limit)").map(\.1) }
    }

    public func clearLog() { sync { try? db.execute("DELETE FROM log") } }
}

/// The few SQLite calls the store needs. Rows are JSON, keyed by id.
private final class Database {
    private var handle: OpaquePointer?
    private var statements: [String: OpaquePointer] = [:]
    private var depth = 0
    private let encoder = JSONEncoder(), decoder = JSONDecoder()
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(path: String) throws {
        guard sqlite3_open(path, &handle) == SQLITE_OK else { throw MailError.missing("Couldn't open the mail database at \(path).") }
        try execute("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL;")
    }

    deinit {
        statements.values.forEach { sqlite3_finalize($0) }
        sqlite3_close(handle)
    }

    func execute(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else {
            throw MailError.missing("Mail database error: \(String(cString: sqlite3_errmsg(handle)))")
        }
    }

    func transaction(_ body: () -> Void) {
        depth += 1
        if depth == 1 { try? execute("BEGIN") }
        body()
        depth -= 1
        if depth == 0 { try? execute("COMMIT") }
    }

    private func prepared(_ sql: String) -> OpaquePointer? {
        if let s = statements[sql] { sqlite3_reset(s); sqlite3_clear_bindings(s); return s }
        var s: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &s, nil) == SQLITE_OK else { return nil }
        statements[sql] = s
        return s
    }

    private func bind(_ s: OpaquePointer?, _ i: Int32, _ d: Data) {
        _ = d.withUnsafeBytes { sqlite3_bind_blob(s, i, $0.baseAddress, Int32($0.count), Self.transient) }
    }

    @discardableResult
    func put<T: Encodable>(_ table: String, id: String, _ value: T) -> Bool {
        guard let json = try? encoder.encode(value) else { return false }
        let s = prepared("INSERT OR REPLACE INTO \(table)(id, json) VALUES(?, ?)")
        sqlite3_bind_text(s, 1, id, -1, Self.transient)
        bind(s, 2, json)
        let result = sqlite3_step(s)
        sqlite3_reset(s)
        return result == SQLITE_DONE
    }

    func append<T: Encodable>(_ table: String, _ value: T) -> Int64 {
        guard let json = try? encoder.encode(value) else { return 0 }
        let s = prepared("INSERT INTO \(table)(json) VALUES(?)")
        bind(s, 1, json)
        sqlite3_step(s)
        sqlite3_reset(s)
        return sqlite3_last_insert_rowid(handle)
    }

    func delete(_ table: String, id: String) {
        let s = prepared("DELETE FROM \(table) WHERE id = ?")
        sqlite3_bind_text(s, 1, id, -1, Self.transient)
        sqlite3_step(s)
        sqlite3_reset(s)
    }

    func rows<T: Decodable>(_ table: String, as type: T.Type, suffix: String = "") -> [(String, T)] {
        let s = prepared("SELECT id, json FROM \(table) \(suffix)")
        defer { sqlite3_reset(s) }
        var out: [(String, T)] = []
        while sqlite3_step(s) == SQLITE_ROW {
            let id = String(cString: sqlite3_column_text(s, 0))
            guard let blob = sqlite3_column_blob(s, 1) else { continue }
            let json = Data(bytes: blob, count: Int(sqlite3_column_bytes(s, 1)))
            if let v = try? decoder.decode(T.self, from: json) { out.append((id, v)) }
        }
        return out
    }

    func set<T: Encodable>(_ key: String, _ value: T) { put("kv", id: key, value) }

    func value<T: Decodable>(_ key: String) -> T? {
        rows("kv", as: T.self, suffix: "WHERE id = '\(key)'").first?.1
    }
}
