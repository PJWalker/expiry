import Foundation
import Observation

/// A finished message that hasn't gone out yet: it can still be undone, is scheduled, or is waiting for the network.
public struct QueuedMessage: Codable, Hashable, Identifiable, Sendable {
    public enum State: Codable, Hashable, Sendable {
        case waiting
        case sending
        /// It won't be tried again until the user says so.
        case failed(String)
        /// Still being written when the app quit. It's opened again at the next start, never sent.
        case editing
    }
    public var id = UUID()
    public var accountID: String
    public var message: OutgoingMessage
    /// Row of the message being answered.
    public var replyingTo: String?
    /// Row of the draft this was written in.
    public var savedDraft: String?
    public var sendAt: Date
    /// The user chose the time. Otherwise it is only held back for a moment, for Undo Send.
    public var isScheduled: Bool
    public var state = State.waiting
    /// Why the last attempt failed, if another one will follow.
    public var delay: String?
    public var attempts = 0

    public init(accountID: String, message: OutgoingMessage, replyingTo: String? = nil, savedDraft: String? = nil, sendAt: Date, isScheduled: Bool) {
        self.accountID = accountID; self.message = message; self.replyingTo = replyingTo; self.savedDraft = savedDraft
        self.sendAt = sendAt; self.isScheduled = isScheduled
    }

    public var problem: String? { if case .failed(let s) = state { s } else { nil } }
    public var title: String { message.subject.isEmpty ? "(No Subject)" : message.subject }
}

/// Sends messages when their time has come. They are kept on disk, so quitting or a crash loses nothing.
@MainActor @Observable
public final class Outbox {
    /// Soonest first.
    public private(set) var items: [QueuedMessage] = []
    @ObservationIgnored private let store: MailStore
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let deliver: @MainActor (QueuedMessage) async throws -> Void
    @ObservationIgnored public var onSent: @MainActor (QueuedMessage) -> Void = { _ in }
    @ObservationIgnored public var onFailure: @MainActor (QueuedMessage) -> Void = { _ in }
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var isRunning = false

    public init(store: MailStore, now: @escaping @MainActor () -> Date = { Date() }, deliver: @escaping @MainActor (QueuedMessage) async throws -> Void) {
        self.store = store; self.now = now; self.deliver = deliver
        items = store.outbox().sorted { $0.sendAt < $1.sendAt }
        // The app stopped in the middle of sending these. Trying again could send them twice.
        for m in items where m.state == .sending { set(m.id) { $0.state = .failed(MailError.unconfirmed.localizedDescription) } }
    }

    public var pending: [QueuedMessage] { items.filter { !$0.isScheduled && $0.problem == nil && $0.state != .editing } }
    public var scheduled: [QueuedMessage] { items.filter { $0.isScheduled && $0.problem == nil && $0.state != .editing } }
    public var unfinished: [QueuedMessage] { items.filter { $0.state == .editing } }
    public var failed: [QueuedMessage] { items.filter { $0.problem != nil } }

    /// Sends what's due from now on.
    public func start() {
        guard timer == nil else { return }
        timer = Task { [weak self] in
            while !Task.isCancelled {
                await self?.run()
                // Not one long sleep until the next message: the clock may be changed meanwhile.
                guard let wait = self?.untilNext else { return }
                try? await Task.sleep(for: .seconds(wait))
            }
        }
    }

    private var untilNext: Double {
        let next = items.filter { $0.state == .waiting }.map(\.sendAt).min()
        return min(30, max(0.2, next.map { $0.timeIntervalSince(now()) } ?? 30))
    }

    private func restart() {
        // While it runs, it looks for the next message by itself.
        guard timer != nil, !isRunning else { return }
        timer?.cancel()
        timer = nil
        start()
    }

    /// Takes over a message. Throws if it can't be stored; the caller must then keep it.
    public func add(_ m: QueuedMessage) throws {
        guard store.saveToOutbox(m) else { throw MailError.missing("The message couldn't be stored on this Mac. Is the disk full?") }
        items.append(m)
        items.sort { $0.sendAt < $1.sendAt }
        restart()
    }

    /// Takes a message out to edit it again. Nil if it's too late.
    public func take(_ id: UUID) -> QueuedMessage? {
        guard let m = items.first(where: { $0.id == id }), m.state != .sending else { return nil }
        remove(id)
        return m
    }

    public func sendNow(_ id: UUID) {
        guard items.first(where: { $0.id == id })?.state != .sending else { return }
        set(id) { $0.state = .waiting; $0.sendAt = now(); $0.isScheduled = false; $0.delay = nil }
        restart()
    }

    /// Sends messages that are only held back for Undo Send, without waiting any longer. For quitting.
    public func flush() async {
        for m in pending where m.state == .waiting { set(m.id) { $0.sendAt = now() } }
        while isRunning { try? await Task.sleep(for: .milliseconds(50)) }
        await run()
    }

    /// Sends everything that is due, one after the other.
    func run() async {
        guard !isRunning else { return }
        isRunning = true
        defer { isRunning = false }
        while let m = items.first(where: { $0.state == .waiting && $0.sendAt <= now() }) {
            set(m.id) { $0.state = .sending }
            do {
                try await deliver(m)
                remove(m.id)
                onSent(m)
            } catch {
                let retries = Self.canRetry(error)
                set(m.id) {
                    $0.attempts += 1
                    if retries {
                        $0.state = .waiting
                        $0.delay = error.localizedDescription
                        $0.sendAt = now().addingTimeInterval(min(900, 15 * pow(2, Double($0.attempts - 1))))
                    } else {
                        $0.state = .failed(error.localizedDescription)
                    }
                }
                if !retries, let failed = items.first(where: { $0.id == m.id }) { onFailure(failed) }
            }
        }
    }

    /// Only when the message certainly didn't go out, and trying again may help: the network was down, say.
    static func canRetry(_ error: Error) -> Bool {
        switch error as? MailError {
        case nil, .connectionClosed: true
        default: false
        }
    }

    private func set(_ id: UUID, _ change: (inout QueuedMessage) -> Void) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[i])
        _ = store.saveToOutbox(items[i])
        items.sort { $0.sendAt < $1.sendAt }
    }

    private func remove(_ id: UUID) {
        items.removeAll { $0.id == id }
        store.removeFromOutbox(id)
    }
}

/// Times offered for sending later.
public enum SendTime {
    public static func suggestions(now: Date = Date(), calendar: Calendar = .current) -> [(title: String, date: Date)] {
        func at(_ hour: Int, daysFromNow days: Int) -> Date? {
            calendar.date(byAdding: .day, value: days, to: now).flatMap { calendar.date(bySettingHour: hour, minute: 0, second: 0, of: $0) }
        }
        var out: [(String, Date)] = []
        // Just after midnight, "tomorrow morning" would be ambiguous.
        if calendar.component(.hour, from: now) < 5, let d = at(8, daysFromNow: 0) { out.append(("This Morning", d)) }
        if let d = at(21, daysFromNow: 0), d.timeIntervalSince(now) > 1800 { out.append(("Tonight", d)) }
        if let d = at(8, daysFromNow: 1) { out.append(("Tomorrow Morning", d)) }
        let toMonday = (9 - calendar.component(.weekday, from: now)) % 7   // Sunday is 1
        if toMonday != 1, let d = at(8, daysFromNow: toMonday == 0 ? 7 : toMonday) { out.append(("Monday Morning", d)) }
        return out
    }
}

public struct WritingSettings: Codable, Hashable, Sendable {
    public struct Template: Codable, Hashable, Identifiable, Sendable {
        public var id = UUID()
        public var name: String
        public var subject = ""
        /// As `RichText` writes it.
        public var html = ""
        public init(name: String, subject: String = "", html: String = "") { self.name = name; self.subject = subject; self.html = html }
    }
    /// By account, as `RichText` writes them.
    public var signatures: [String: String] = [:]
    public var templates: [Template] = []
    public init() {}
}
