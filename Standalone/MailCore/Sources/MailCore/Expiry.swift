import Foundation

/// How long a message matters. Set by the user, a rule, a built-in rule or the on-device model.
public struct Expiry: Codable, Hashable, Sendable {
    public enum Category: String, Codable, CaseIterable, Sendable {
        case unassessed      // waiting for the model
        case fleeting        // notification: archive after a day
        case dated           // relevant until a date: archive the day after it
        case needsAttention  // needs a reply or action: stays in the Inbox

        public var label: String {
            switch self {
            case .unassessed: "Not assessed"
            case .fleeting: "Fleeting"
            case .dated: "Until a date"
            case .needsAttention: "Needs attention"
            }
        }
    }
    public enum Source: String, Codable, Sendable { case model, rule, user
        case builtIn   // see BuiltInRules
    }

    public var category: Category = .unassessed
    public var source: Source = .model
    public var relevantUntil: Date?
    public var archiveAt: Date?          // nil = never
    public var reason: String?
    public var supersedeChecked = false

    public init() {}

    public static let fleeting: TimeInterval = 24 * 60 * 60

    public mutating func set(_ category: Category, source: Source, received: Date, until: Date? = nil, calendar: Calendar = .current) {
        self.category = category
        self.source = source
        relevantUntil = until
        switch category {
        case .unassessed, .needsAttention:
            archiveAt = nil
        case .fleeting:
            archiveAt = received.addingTimeInterval(Self.fleeting)
        case .dated:
            if let until {
                // A concert ticket is useful until the concert is over, so it goes
                // at the end of the day after it.
                archiveAt = calendar.date(byAdding: .day, value: 2, to: calendar.startOfDay(for: until))
            } else {
                // No usable date: keep it, rather than archive by mistake.
                self.category = .needsAttention
                archiveAt = nil
            }
        }
    }

    mutating func apply(_ a: Assessment, source: Source, received: Date) {
        set(a.category, source: source, received: received, until: a.until)
        // A date that has already passed means the message is stale, not urgent.
        if category == .dated, let at = archiveAt, at < received.addingTimeInterval(Self.fleeting) {
            set(.fleeting, source: source, received: received)
        }
        reason = a.reason
    }

    /// Nothing is archived before the user has had a day to see it, e.g. after the Mac was off for a week.
    public mutating func giveGrace(now: Date) {
        if let a = archiveAt { archiveAt = max(a, now.addingTimeInterval(Self.fleeting)) }
    }
}

/// A manual override. The first enabled rule that matches decides; no match = the built-in rules, then the model.
public struct Rule: Codable, Identifiable, Hashable, Sendable {
    public enum Field: String, Codable, CaseIterable, Sendable { case from, to, subject }
    public enum Op: String, Codable, CaseIterable, Sendable {
        case contains, equals, endsWith
        public var label: String { self == .endsWith ? "ends with" : rawValue }
    }
    public enum Outcome: String, Codable, CaseIterable, Sendable {
        case assess, fleeting, afterDays, keep
        public var label: String {
            switch self {
            case .assess: "Let the model decide"
            case .fleeting: "Expire after 1 day"
            case .afterDays: "Expire after…"
            case .keep: "Never expire"
            }
        }
    }
    /// What happens to a sender's older messages when a new one arrives.
    public enum Supersede: String, Codable, CaseIterable, Sendable {
        case assess, always, never
        public var label: String {
            switch self {
            case .assess: "Model decides"
            case .always: "Always replaced by newest"
            case .never: "Never replaced"
            }
        }
    }

    public var id = UUID()
    public var enabled = true
    public var field: Field = .from
    public var op: Op = .contains
    public var value = ""
    public var outcome: Outcome = .fleeting
    public var days = 7
    public var supersede: Supersede = .assess

    public init(field: Field = .from, op: Op = .contains, value: String = "", outcome: Outcome = .fleeting) {
        self.field = field; self.op = op; self.value = value; self.outcome = outcome
    }

    /// Set when the rule is a per-sender one, as managed in Settings > Senders.
    public var sender: String? { field == .from && op == .equals && value.contains("@") ? value.lowercased() : nil }

    public func matches(_ m: MessageRecord) -> Bool {
        let v = value.trimmingCharacters(in: .whitespaces).lowercased()
        guard enabled, !v.isEmpty else { return false }
        func test(_ s: String) -> Bool {
            switch op {
            case .contains: s.lowercased().contains(v)
            case .equals: s.lowercased() == v
            case .endsWith: s.lowercased().hasSuffix(v)
            }
        }
        func test(_ a: Address) -> Bool { test(a.email) || (!a.name.isEmpty && test(a.name)) }
        return switch field {
        case .from: test(m.from)
        case .to: (m.to + m.cc).contains(where: test)
        case .subject: test(m.subject)
        }
    }
}

public struct LogEntry: Codable, Identifiable, Hashable, Sendable {
    public enum Event: String, Codable, Sendable { case assessed, overridden, superseded, expired, error }
    public var id = UUID()
    public var date: Date
    public var event: Event
    public var subject: String
    public var from: String
    public var category: Expiry.Category?
    public var archiveAt: Date?
    public var detail: String?
}

public struct Assessment: Sendable {
    public var category: Expiry.Category
    public var until: Date?
    public var reason: String
    public init(category: Expiry.Category, until: Date? = nil, reason: String) {
        self.category = category; self.until = until; self.reason = reason
    }
}

/// The assessor can't answer right now. The message stays unassessed and is tried again later.
public struct AssessmentPostponed: LocalizedError {
    public var errorDescription: String?
    public init(_ reason: String) { errorDescription = reason }
}

/// Judges messages. The app uses Apple's on-device model; tests use a stand-in.
public protocol MessageAssessor: Sendable {
    /// Why no assessment is possible, or nil if it is.
    var unavailableReason: String? { get }
    /// - facts: what the app could tell for certain, in plain sentences.
    func assess(_ m: MessageRecord, text: String, facts: [String]) async throws -> Assessment
    /// Indices into `older` of messages that `newest` makes pointless.
    func obsolete(newest: MessageRecord, older: [MessageRecord]) async throws -> (indices: [Int], reason: String)
}

/// Assesses Inbox mail and archives what has expired. Never deletes anything.
public final class ExpiryEngine: @unchecked Sendable {
    private let store: MailStore
    private let assessor: MessageAssessor
    private let lock = AsyncLock()
    public var now: @Sendable () -> Date = { Date() }

    public init(store: MailStore, assessor: MessageAssessor) { self.store = store; self.assessor = assessor }

    /// Returns a problem to show the user, if any. Safe to call often.
    @discardableResult
    public func run() async -> String? {
        await lock.acquire()
        let problem = await assessNew()
        await checkSuperseded()
        archiveExpired()
        await lock.release()
        return problem
    }

    /// Queues mail that was in the Inbox before the account was added.
    public func assessExisting(since: Date?) {
        store.update(where: { $0.isInInbox && $0.expiry == nil && $0.received >= (since ?? .distantPast) }) { $0.expiry = Expiry() }
    }

    // MARK: Steps

    private func assessNew() async -> String? {
        let added = Dictionary(uniqueKeysWithValues: store.accounts.map { ($0.id, $0.addedAt) })
        store.update(where: { $0.isInInbox && $0.expiry == nil && $0.received >= (added[$0.accountID] ?? .distantFuture) }) { $0.expiry = Expiry() }

        let pending = store.messages { $0.isInInbox && $0.expiry?.category == .unassessed }.sorted { $0.received > $1.received }
        var problem: String?
        let known = pending.isEmpty ? (people: [], conversations: []) : store.writtenTo()
        assessing: for m in pending {
            var e = Expiry()
            let rule = store.rules.first { $0.matches(m) }
            var facts: [String] = []
            // Any rule of the user's, "Let the model decide" included, goes before the built-in ones.
            if rule == nil {
                switch BuiltInRules(m, part: store.part(of: m)).judge(
                    inOwnConversation: known.conversations.contains(m.accountID + "|" + m.threadKey),
                    isCorrespondent: known.people.contains(m.from.email.lowercased())) {
                case .decided(let a): e.apply(a, source: .builtIn, received: m.received)
                case .deferred(let f): facts = f
                }
            }
            if e.category != .unassessed {
                // A built-in rule was sure. This works without the model, too.
            } else if let rule, rule.outcome != .assess {
                switch rule.outcome {
                case .fleeting: e.set(.fleeting, source: .rule, received: m.received)
                case .keep: e.set(.needsAttention, source: .rule, received: m.received)
                case .afterDays:
                    e.category = .dated
                    e.source = .rule
                    e.archiveAt = m.received.addingTimeInterval(TimeInterval(rule.days) * 86_400)
                case .assess: break
                }
                e.reason = "Rule: \(rule.field.rawValue) \(rule.op.label) “\(rule.value)”"
            } else if let reason = assessor.unavailableReason {
                problem = reason   // stays unassessed, so it is kept and tried again later
                continue
            } else {
                do {
                    e.apply(try await assessor.assess(m, text: store.text(of: m), facts: facts), source: .model, received: m.received)
                } catch let e as AssessmentPostponed {
                    problem = e.localizedDescription
                    break assessing
                } catch {
                    // One unreadable message mustn't be retried for ever, or block the others.
                    problem = "Couldn't assess “\(m.subject)”: \(error.localizedDescription)"
                    e.set(.needsAttention, source: .model, received: m.received)
                    e.reason = "Kept: the model couldn't assess it."
                    store.log(.error, m, detail: error.localizedDescription, at: now())
                }
            }
            e.giveGrace(now: now())
            let result = e
            // The user may have decided while the model was thinking. Their choice stands.
            store.update(where: { $0.id == m.id && $0.expiry?.category == .unassessed }) { $0.expiry = result }
            if let saved = store.message(m.id), saved.expiry == result { store.log(.assessed, saved, detail: result.reason, at: now()) }
        }
        return problem
    }

    private func checkSuperseded() async {
        let candidates = store.messages { !$0.isHandled && $0.expiry != nil && $0.expiry?.category != .unassessed }
        for (_, group) in Dictionary(grouping: candidates, by: { $0.accountID + $0.from.email.lowercased() }) where group.count > 1 {
            let sorted = group.sorted { $0.received > $1.received }
            let newest = sorted[0]
            guard newest.expiry?.supersedeChecked == false else { continue }
            let older = Array(sorted.dropFirst().filter { Self.mayBeReplaced($0) }.prefix(8))
            let setting = store.rules.first { $0.enabled && $0.sender == newest.from.email.lowercased() }?.supersede ?? .assess
            var obsolete: [MessageRecord] = [], why = ""
            switch setting {
            case .never: break
            case .always: obsolete = older; why = "Sender setting."
            case .assess:
                guard !older.isEmpty else { break }
                guard assessor.unavailableReason == nil, let r = try? await assessor.obsolete(newest: newest, older: older) else { continue }
                obsolete = r.indices.filter(older.indices.contains).map { older[$0] }
                why = r.reason
            }
            let addedAt = store.accounts.first { $0.id == newest.accountID }?.addedAt ?? .distantPast
            for m in obsolete {
                // Mail from before the account was added goes only after the promised day.
                let at = m.received < addedAt ? min(m.expiry?.archiveAt ?? .distantFuture, now().addingTimeInterval(Expiry.fleeting)) : now()
                store.update(where: { $0.id == m.id && !$0.isHandled && Self.mayBeReplaced($0) }) {
                    $0.expiry?.archiveAt = at
                    $0.expiry?.reason = "Replaced by “\(newest.subject)”. \(why)"
                }
                if let saved = store.message(m.id) { store.log(.superseded, saved, detail: saved.expiry?.reason, at: now()) }
            }
            store.update(where: { $0.id == newest.id }) { $0.expiry?.supersedeChecked = true }
        }
    }

    /// "Never expire", from the user or any rule, holds against newer mail too.
    private static func mayBeReplaced(_ m: MessageRecord) -> Bool {
        guard let e = m.expiry else { return false }
        return e.source != .user && !([.rule, .builtIn].contains(e.source) && e.category == .needsAttention)
    }

    private func archiveExpired() {
        let at = now()
        let due = store.messages { ($0.expiresAt ?? .distantFuture) <= at }
        guard !due.isEmpty else { return }
        store.archive(due.map(\.id), expiredAt: at)
        for m in due { store.log(.expired, m, detail: m.expiry?.reason, at: at) }
    }
}
