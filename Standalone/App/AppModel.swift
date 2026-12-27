import AppKit
import MailCore
import SwiftUI
import UserNotifications

/// A message being written, in its own window.
struct ComposeDraft: Identifiable, Equatable {
    let id = UUID()
    /// Its body is empty until it is sent or saved: `text` holds what is written.
    var message: OutgoingMessage
    var accountID: String
    var text = NSAttributedString()
    var to = ""
    var cc = ""
    var bcc = ""
    var replyingTo: String?      // row of the message being answered
    var savedDraft: String?      // row of the draft being edited
    var needsSaving = false      // an earlier attempt to save it failed
}

/// Something the user is asked for about conversations, in a popover beside them: a date, or a new label's name.
struct Prompt: Identifiable {
    enum Kind { case due, expiry, snooze, newLabel }
    let id = UUID()
    var kind: Kind
    var conversations: [Conversation]
    /// The row of the message list, or the message's header, that it points at.
    var row: String
}

/// Something that went wrong. It stays at the bottom of the sidebar until the user closes it.
struct Notice: Identifiable {
    let id = UUID()
    var text: String
    /// A message that couldn't be saved, and can be opened again.
    var draft: UUID?
}

@MainActor @Observable
final class AppModel {
    struct Place: Hashable, Codable {
        var accountID: String?   // nil = all accounts
        var view: MailView
    }

    let store: MailStore
    let isDemo: Bool
    let avatars: Avatars
    private let engine: ExpiryEngine
    private let assessor = OnDeviceAssessor()
    @ObservationIgnored private var services: [String: SyncService] = [:]
    @ObservationIgnored private var loops: [String: [Task<Void, Never>]] = [:]
    @ObservationIgnored private var expiryLoop: Task<Void, Never>?
    @ObservationIgnored private var syncSoon: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var reloadPending = false
    @ObservationIgnored private var wakeAt: Date?
    @ObservationIgnored private var wakeTask: Task<Void, Never>?
    @ObservationIgnored let notifier: Notifier
    @ObservationIgnored weak var undoManager: UndoManager?
    /// Set by the main window. It keeps working after that window is closed.
    @ObservationIgnored var openWindow: OpenWindowAction? { didSet { if openWindow != nil { onWindow.forEach { $0() }; onWindow = [] } } }
    /// What to do once there is a window, when a notification launched the app.
    @ObservationIgnored private var onWindow: [() -> Void] = []

    // Shown by the views
    private(set) var accounts: [Account] = []
    /// In the order shown. `conversations` is the same, without the groups.
    private(set) var groups: [ConversationGroup] = []
    private(set) var conversations: [Conversation] = []
    /// Groups start folded.
    private(set) var openGroups: Set<String> = []
    var grouping = UserDefaults.standard.string(forKey: "grouping").flatMap(ListGrouping.init(rawValue:)) ?? .sender {
        didSet { UserDefaults.standard.set(grouping.rawValue, forKey: "grouping"); openGroups = []; reload() }
    }
    var sort = UserDefaults.standard.string(forKey: "sort").flatMap(ListSort.init(rawValue:)) ?? .newest {
        didSet { UserDefaults.standard.set(sort.rawValue, forKey: "sort"); reload() }
    }
    private(set) var counts: [Place: Int] = [:]
    /// Who the newest unread Inbox messages are from, newest first. For the Dock.
    @ObservationIgnored private var unread: [Address] = []
    private(set) var revision = 0
    private(set) var syncing: Set<String> = []
    private(set) var problems: [String: String] = [:]     // account id, or "expiry"
    private(set) var isAssessing = false
    private(set) var notices: [Notice] = []
    /// Goes up when the search field should take the keyboard.
    var searchRequests = 0
    /// Where the message list is in the window. The search field lines up with it.
    var listColumn = CGRect.zero
    let toolbarItems = ToolbarItems()
    let actions = MessageActions()
    var prompt: Prompt?
    let finder = MessageFinder()
    /// Messages whose remote images the user asked for.
    var allowsImages: Set<String> = []
    private var summaries: [String: GeneratedSummary] = [:]
    var place: Place? = Place(accountID: nil, view: .inbox) { didSet { if place != oldValue { selection = []; serverSearch = ""; reload() } } }
    /// Ids of conversations, and of groups selected by their heading.
    var selection: Set<String> = [] { didSet { if selection != oldValue { selectionChanged() } } }
    var search = "" { didSet { if search != oldValue { reload() } } }
    private(set) var serverSearch = ""
    /// What the server found for `serverSearch`. It also looks in text that isn't on this Mac.
    @ObservationIgnored private var serverFound: Set<String> = []
    @ObservationIgnored private var expiryAgain = false
    var showsConversations = UserDefaults.standard.object(forKey: "conversations") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showsConversations, forKey: "conversations"); selection = []; reload() }
    }
    @ObservationIgnored private var drafts: [UUID: ComposeDraft] = [:]
    /// Messages with text that is neither sent nor saved. Quitting would lose it.
    @ObservationIgnored private(set) var unsent: Set<UUID> = []
    /// Finished messages: held back for Undo Send, scheduled, or waiting for the network.
    @ObservationIgnored private(set) var outbox: Outbox!
    /// Messages to open in their own windows. The main window does so.
    var composeRequests: [UUID] = []
    /// UndoManager doesn't keep its targets alive.
    @ObservationIgnored private var undoTargets: [UUID: NSObject] = [:]
    /// Signatures and templates.
    var writing = WritingSettings() { didSet { if writing != oldValue { store.writing = writing } } }
    private(set) var addressBook = AddressBook()
    func setUnsent(_ id: UUID, _ on: Bool) { if on { unsent.insert(id) } else { unsent.remove(id) } }

    init() {
        isDemo = CommandLine.arguments.contains("--demo")
        let dir = isDemo
            ? FileManager.default.temporaryDirectory.appendingPathComponent("expiry-demo-\(UUID().uuidString)")
            : URL.applicationSupportDirectory.appendingPathComponent("Expiry", isDirectory: true)
        do { store = try MailStore(directory: dir) } catch {
            // Without its database the app can't do anything useful, and guessing could lose data.
            let a = NSAlert()
            a.messageText = "Expiry can't open its mail database."
            a.informativeText = error.localizedDescription
            a.runModal()
            exit(1)
        }
        store.loggingEnabled = UserDefaults.standard.object(forKey: "logDecisions") as? Bool ?? true
        engine = ExpiryEngine(store: store, assessor: assessor)
        notifier = Notifier(store: store)
        avatars = Avatars(directory: dir, isDemo: isDemo)
        if isDemo { DemoData.fill(store); avatars.fillDemo() }
        avatars.changed = { [weak self] in self?.showBadge() }
        writing = store.writing
        outbox = Outbox(store: store) { [weak self] m in
            guard let self else { throw CancellationError() }
            try await deliver(m)
        }
        outbox.onSent = { [weak self] m in
            guard let self else { return }
            forgetUndo(m.id)
            Task { await self.sync(m.accountID) }
        }
        outbox.onFailure = { [weak self] m in self?.sendingFailed(m) }
        reload()
        if isDemo, let c = conversations.first(where: { $0.expiresAt != nil && $0.hasDate }) { selection = [c.id] }
    }

    // MARK: Telling and asking the user

    func report(_ text: String, draft: UUID? = nil) {
        notices.removeAll { $0.text == text && $0.draft == draft }
        notices.append(Notice(text: text, draft: draft))
    }

    func close(_ n: Notice) { notices.removeAll { $0.id == n.id } }

    /// - anchor: the header it was asked from, if it wasn't the message list.
    func ask(_ kind: Prompt.Kind, _ cs: [Conversation], from anchor: String? = nil) {
        guard let first = cs.first else { return }
        if let anchor { prompt = Prompt(kind: kind, conversations: cs, row: anchor); return }
        let group = groups.first { $0.conversations.contains { $0.id == first.id } }
        prompt = Prompt(kind: kind, conversations: cs, row: group.flatMap { hasHeading($0) && !isOpen($0) ? $0.id : nil } ?? first.id)
    }

    // MARK: Running

    func start() async {
        store.onChange { [weak self] in Task { @MainActor in self?.scheduleReload() } }
        showBadge()   // macOS clears the one set in init when launching finishes
        if isDemo {
            outbox.start()
            if CommandLine.arguments.contains("--compose"), let d = reply(to: conversations.first?.latest, all: true) { composeRequests.append(open(d)) }
        }
        guard !isDemo, expiryLoop == nil else { return }
        Task { await avatars.loadContacts() }
        for a in accounts { startSync(a) }
        composeRequests += outbox.unfinished.compactMap { takeBack($0.id) }
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [Self.reminder])
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [Self.reminder])
        outbox.start()   // needs the accounts' connections
        expiryLoop = Task { [weak self] in
            while !Task.isCancelled {
                self?.wakeSnoozed()   // the timer misses changes to the Mac's clock
                await self?.runExpiry()
                try? await Task.sleep(for: .seconds(300))
            }
        }
        await notifier.requestPermission()
    }

    private func startSync(_ a: Account) {
        guard !isDemo, loops[a.id] == nil else { return }
        let service = SyncService(account: a, store: store, password: { try Keychain.password(for: a.id) })
        services[a.id] = service
        loops[a.id] = [
            // Regular checks…
            Task { [weak self] in
                while !Task.isCancelled {
                    let signedIn = await self?.sync(a.id) ?? false
                    // Repeating a refused password quickly can get an account locked.
                    try? await Task.sleep(for: .seconds(signedIn ? 120 : 1800))
                }
            },
            // …and at once when the server says something changed.
            Task { [weak self] in
                var pause = 5.0
                while !Task.isCancelled {
                    do {
                        try await service.waitForInboxChange()
                        pause = 5
                        await self?.sync(a.id)
                    } catch {
                        if case MailError.authentication = error { pause = 1800 }
                        try? await Task.sleep(for: .seconds(pause))
                        pause = min(pause * 2, 600)
                    }
                }
            },
        ]
    }

    /// Returns false if the server refused the password.
    @discardableResult
    private func sync(_ id: String, full: Bool = false) async -> Bool {
        guard let service = services[id] else { return true }
        syncing.insert(id)
        defer { syncing.remove(id) }
        do {
            let new = try await service.sync(full: full)
            problems[id] = nil
            if !new.isEmpty { notifier.received(new); await runExpiry() }
        } catch is CancellationError {
        } catch {
            problems[id] = error.localizedDescription
            if case MailError.authentication = error { return false }
        }
        return true
    }

    func refresh(full: Bool = false) async {
        if isDemo {
            syncing = Set(accounts.map(\.id))
            try? await Task.sleep(for: .seconds(2))
            syncing = []
        }
        await withTaskGroup(of: Void.self) { g in
            for a in accounts { g.addTask { _ = await self.sync(a.id, full: full) } }
        }
        await runExpiry()
    }

    /// Sends the user's changes shortly after they happen. A short pause lets several go together.
    private func pushChanges() {
        guard !isDemo else { return }
        for a in accounts where !store.ops(for: a.id).isEmpty && syncSoon[a.id] == nil {
            syncSoon[a.id] = Task { [weak self] in
                try? await Task.sleep(for: .seconds(1))
                self?.syncSoon[a.id] = nil
                await self?.sync(a.id)
            }
        }
    }

    func runExpiry() async {
        guard !isDemo else { return }
        if isAssessing { expiryAgain = true; return }
        isAssessing = true
        repeat {
            expiryAgain = false
            problems["expiry"] = await engine.run()
        } while expiryAgain
        isAssessing = false
        notifier.check(waits: false)
        pushChanges()
    }

    /// Shows snoozed mail again when its time has come.
    private func wakeSnoozed() {
        wakeAt = nil
        let back = store.wakeSnoozed()
        if !isDemo { back.prefix(4).forEach(notifier.returned) }
        reload()   // sets the timer for the next one
        if !back.isEmpty { pushChanges() }
    }

    private func setWakeTimer(_ next: Date?) {
        guard next != wakeAt else { return }
        wakeAt = next
        wakeTask?.cancel()
        wakeTask = next.map { date in
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(max(0, date.timeIntervalSinceNow) + 0.5))
                if !Task.isCancelled { self?.wakeSnoozed() }
            }
        }
    }

    func assessExisting(days: Int?) async {
        engine.assessExisting(since: days.map { Date().addingTimeInterval(-Double($0) * 86_400) })
        await runExpiry()
    }

    // MARK: List

    private func scheduleReload() {
        guard !reloadPending else { return }
        reloadPending = true
        Task {
            try? await Task.sleep(for: .milliseconds(60))
            reloadPending = false
            reload()
        }
    }

    private func reload() {
        accounts = store.accounts
        let all = store.allMessages()
        if let place {
            let words = search.trimmingCharacters(in: .whitespaces)
            // As in Gmail, a search covers all mail, not just what's on screen.
            let view: MailView = SearchQuery(words).isEmpty || place.view == .trash || place.view == .junk ? place.view : .all
            var list = Conversation.group(all, in: view, accountID: place.accountID, matching: words,
                                          including: words == serverSearch ? serverFound : [])
            if !showsConversations {
                list = list.flatMap { c in
                    c.matching.map { Conversation(id: c.id + "|" + $0.id, accountID: c.accountID, messages: [$0], matching: [$0]) }
                }
            }
            groups = Arrangement(grouping: grouping, sort: sort, view: place.view, own: ownAddresses,
                                 accountNames: Dictionary(accounts.map { ($0.id, $0.label) }, uniquingKeysWith: { a, _ in a })).groups(list)
            conversations = groups.flatMap(\.conversations)
        } else {
            groups = []
            conversations = []
        }
        let ids = Set(conversations.map(\.id) + groups.filter(hasHeading).map(\.id))
        if !selection.isSubset(of: ids) { selection.formIntersection(ids) }
        revealSelection()   // new mail or another grouping can put it in a folded group

        var counts: [Place: Int] = [:]
        for m in all where !m.isHidden {
            var places: [MailView] = []
            if MailView.inbox.contains(m), !m.seen { places.append(.inbox) }
            if m.labels.contains(Label.drafts) { places.append(.drafts) }
            if m.due != nil { places.append(.due) }
            if MailView.snoozed.contains(m) { places.append(.snoozed) }
            if m.expiresAt != nil { places.append(.expiring) }
            if !m.seen { places += m.userLabels.map(MailView.label) }
            for v in places {
                counts[Place(accountID: nil, view: v), default: 0] += 1
                counts[Place(accountID: m.accountID, view: v), default: 0] += 1
            }
        }
        self.counts = counts
        unread = all.filter { MailView.inbox.contains($0) && !$0.seen }.sorted { ($0.arrived, $0.id) > ($1.arrived, $1.id) }
            .prefix(DockBadge.most).map(\.from)
        showBadge()
        setWakeTimer(all.compactMap(\.snoozedUntil).min())
        notifier.check()
        revision += 1
    }

    private func showBadge() {
        let count = counts[Place(accountID: nil, view: .inbox)] ?? 0
        DockBadge.show(count: count, faces: unread.map { ($0, avatars.picture(of: $0.email, allowsLogo: true)) })
        if count <= DockBadge.most { for a in unread { Task { await avatars.load(a.email, own: ownAddresses) } } }
    }

    var placeTitle: String {
        guard let p = place else { return "Mail" }
        return p.accountID == nil && p.view == .inbox ? "All Inboxes" : p.view.title
    }

    /// A sender's only conversation is shown as itself: a heading would repeat it and cost a click.
    func hasHeading(_ g: ConversationGroup) -> Bool { grouping != .none && !(grouping == .sender && g.conversations.count == 1) }
    func isOpen(_ g: ConversationGroup) -> Bool { !hasHeading(g) || openGroups.contains(g.id) }

    func toggleGroup(_ id: String) {
        guard openGroups.remove(id) != nil else { openGroups.insert(id); return }
        // Folding away the selection moves it to the heading.
        let hidden = conversations(in: [id]).map(\.id)
        if !selection.isDisjoint(with: hidden) { selection = selection.subtracting(hidden).union([id]) }
    }

    /// The group whose heading is the whole selection. The message pane shows all its mail.
    var selectedGroup: ConversationGroup? {
        guard selection.count == 1, let id = selection.first else { return nil }
        return groups.first { $0.id == id && $0.conversations.count > 1 }
    }

    func markRead(_ m: MessageRecord) {
        guard !m.seen else { return }
        store.setSeen([m.id], true)
        pushChanges()
    }

    /// The right and left arrow keys, as in an outline. Left on a conversation goes to its heading.
    func unfold(_ open: Bool) -> Bool {
        guard selection.count == 1, let id = selection.first,
              let g = groups.first(where: { g in hasHeading(g) && (g.id == id || !open && g.conversations.contains { $0.id == id }) }),
              g.id != id || openGroups.contains(id) != open else { return false }
        if g.id != id { selection = [g.id] } else if open { openGroups.insert(id) } else { openGroups.remove(id) }
        return true
    }

    private func revealSelection() {
        for g in groups where !isOpen(g) && g.conversations.contains(where: { selection.contains($0.id) }) { openGroups.insert(g.id) }
    }

    /// The rows that can be selected next, without the headings of open groups.
    private var rows: [String] { groups.flatMap { isOpen($0) ? $0.conversations.map(\.id) : [$0.id] } }

    func select(_ p: Place) { search = ""; place = p }

    var selected: [Conversation] { conversations(in: selection) }
    func conversations(in ids: Set<String>) -> [Conversation] {
        groups.flatMap { g in ids.contains(g.id) ? g.conversations : g.conversations.filter { ids.contains($0.id) } }
    }
    /// The other side of a conversation: who wrote to the user, or whom the user wrote to.
    func correspondent(_ c: Conversation) -> Address { c.correspondent(own: ownAddresses, in: place?.view ?? .inbox) }
    var ownAddresses: Set<String> { Set(accounts.map { $0.address.email.lowercased() }) }

    func labels(of accountID: String) -> [String] {
        store.state(accountID).mailboxes.filter { $0.role == nil && $0.selectable && Label.isUser($0.name) }.map(\.name)
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    func isGmail(_ accountID: String) -> Bool { store.state(accountID).isGmail }

    /// Opening a conversation marks it as read, as in Mail.
    private func selectionChanged() {
        revealSelection()
        let cs = selected
        guard cs.count == 1, let c = cs.first else { return }
        let unread = c.messages.filter { !$0.seen }.map(\.id)
        if !unread.isEmpty { store.setSeen(unread, true); pushChanges() }
    }

    func searchServer() async {
        let text = search.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, !isDemo else { return }
        serverSearch = text
        serverFound = []
        for a in accounts where place?.accountID == nil || place?.accountID == a.id {
            do {
                let rows = try await services[a.id]?.search(text) ?? []
                if serverSearch == text { serverFound.formUnion(rows); reload() }
            } catch { problems[a.id] = error.localizedDescription }
        }
    }

    func loadOlder() async {
        for a in accounts where place?.accountID == nil || place?.accountID == a.id {
            syncing.insert(a.id)
            do { try await services[a.id]?.loadOlder() } catch { problems[a.id] = error.localizedDescription }
            syncing.remove(a.id)
        }
    }

    // MARK: Actions

    var selectionIsUnread: Bool { selected.contains(where: \.isUnread) }
    var selectionIsFlagged: Bool { !selected.isEmpty && selected.allSatisfy(\.isFlagged) }
    var selectionIsJunk: Bool { place?.view == .junk }
    var selectionIsInInbox: Bool { selected.contains { $0.messages.contains(where: \.isInInbox) } }

    /// Runs a change that can be undone with ⌘Z.
    private func change(_ name: String, _ ids: [String], _ body: ([String]) -> Void) {
        guard !ids.isEmpty else { return }
        let before = ids.compactMap(store.message)
        body(ids)
        registerUndo(name, before)
        reload()
        pushChanges()
    }

    private func registerUndo(_ name: String, _ before: [MessageRecord]) {
        undoManager?.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated {
                let now = before.compactMap { model.store.message($0.id) }
                model.store.restore(before)
                model.registerUndo(name, now)   // becomes Redo
                model.reload()
                model.pushChanges()
            }
        }
        undoManager?.setActionName(name)
    }

    /// Selects the next conversation when the selected ones leave the list, as Mail does.
    private func leaving(_ cs: [Conversation], _ action: () -> Void) {
        // A conversation goes too when each message that put it in the list does.
        let gone = Set(cs.flatMap(\.messages).map(\.id))
        let members = Set(cs.map(\.id)).union(conversations.filter { $0.matching.allSatisfy { gone.contains($0.id) } }.map(\.id))
        let whole = groups.filter { hasHeading($0) && $0.conversations.allSatisfy { members.contains($0.id) } }.map(\.id)
        let ids = members.union(whole)
        let wasSelected = !selection.isDisjoint(with: ids)
        var next: String?
        let shown = rows
        if wasSelected, let last = shown.lastIndex(where: ids.contains) {
            next = shown[(last + 1)...].first ?? shown[..<last].last { !ids.contains($0) }
        }
        // Going from a conversation to a folded group would let the next key press archive or delete mail nobody has seen.
        if selection.isDisjoint(with: whole), let n = next, groups.contains(where: { $0.id == n }) { next = nil }
        action()
        guard wasSelected, conversations.allSatisfy({ !members.contains($0.id) }) else { return }
        selection = next.map { [$0] } ?? []
    }

    func archive(_ cs: [Conversation]? = nil) {
        let cs = cs ?? selected
        leaving(cs) { change("Archive", cs.flatMap(\.messages).filter(\.isInInbox).map(\.id)) { store.archive($0) } }
    }

    func trash(_ cs: [Conversation]? = nil) {
        let cs = cs ?? selected
        leaving(cs) { change("Delete", cs.flatMap(\.messages).map(\.id)) { store.trash($0) } }
    }

    func junk(_ cs: [Conversation]? = nil) {
        if selectionIsJunk { return moveToInbox(cs) }
        let cs = cs ?? selected
        // Your own replies in the conversation aren't junk.
        let ids = cs.flatMap(\.messages).filter { !ownAddresses.contains($0.from.email.lowercased()) }.map(\.id)
        leaving(cs) { change("Move to Junk", ids) { store.junk($0) } }
    }

    func moveToInbox(_ cs: [Conversation]? = nil) {
        let cs = cs ?? selected
        leaving(cs) { change("Move to Inbox", cs.flatMap(\.matching).map(\.id)) { store.moveToInbox($0) } }
    }

    func toggleRead(_ cs: [Conversation]? = nil) {
        let cs = cs ?? selected
        let read = cs.contains(where: \.isUnread)
        // Marking as unread concerns the newest message only.
        let ids = read ? cs.flatMap(\.messages).map(\.id) : cs.map(\.latest.id)
        change(read ? "Mark as Read" : "Mark as Unread", ids) { store.setSeen($0, read) }
    }

    func toggleFlag(_ cs: [Conversation]? = nil) {
        let cs = cs ?? selected
        let on = !cs.allSatisfy(\.isFlagged)
        // A flag keeps mail from expiring, so it goes on every Inbox message in the conversation.
        let ids = cs.flatMap { c in on ? Set(c.messages.filter(\.isInInbox) + [c.latest]).map(\.id) : c.messages.map(\.id) }
        change(on ? "Flag" : "Unflag", ids) { store.setFlagged($0, on) }
    }

    func setLabel(_ label: String, on: Bool, _ cs: [Conversation]) {
        change(on ? "Add Label" : "Remove Label", cs.flatMap(\.messages).map(\.id)) { store.setLabel($0, label, on) }
    }

    func move(_ cs: [Conversation], to label: String) {
        leaving(cs) { change("Move", cs.flatMap(\.matching).map(\.id)) { store.move($0, toLabel: label) } }
    }

    /// Conversations dragged onto something in the sidebar.
    func drop(_ ids: [String], on place: Place) -> Bool {
        let dragged = conversations(in: Set(ids))
        // Dragging one of several selected conversations takes them all along.
        let all = selected
        let cs = dragged.contains(where: all.contains) ? all : dragged
        guard !cs.isEmpty, place.accountID == nil || cs.allSatisfy({ $0.accountID == place.accountID }) else { return false }
        switch place.view {
        case .inbox: moveToInbox(cs)
        case .all: archive(cs)
        case .trash: trash(cs)
        case .junk: junk(cs)
        case .flagged: if !cs.allSatisfy(\.isFlagged) { toggleFlag(cs) }
        case .label(let l): move(cs, to: l)
        default: return false
        }
        return true
    }

    func createLabel(_ name: String, accountID: String, then cs: [Conversation]) async {
        do {
            try await services[accountID]?.createLabel(name)
            if isGmail(accountID) { setLabel(name, on: true, cs) } else { move(cs, to: name) }
        } catch { report(error.localizedDescription) }
    }

    private func inboxIDs(_ cs: [Conversation]) -> [String] {
        let ids = cs.flatMap(\.messages).filter(\.isInInbox).map(\.id)
        return ids.isEmpty ? cs.map(\.latest.id) : ids
    }

    func setExpiry(_ cs: [Conversation], _ category: Expiry.Category, until: Date? = nil) {
        change("Change Expiry", inboxIDs(cs)) { store.overrideExpiry($0, category, until: until) }
        if category == .unassessed { Task { await runExpiry() } }
    }

    func setDue(_ cs: [Conversation], _ date: Date?) {
        change(date == nil ? "Remove Due Date" : "Set Due Date", date == nil ? cs.flatMap(\.messages).map(\.id) : inboxIDs(cs)) { store.setDue($0, date) }
    }

    func snooze(_ cs: [Conversation], until date: Date?) {
        let ids = cs.flatMap(\.messages).filter(\.isInInbox).map(\.id)
        leaving(cs) { change(date == nil ? "Return to Inbox" : "Snooze", ids) { store.setSnooze($0, date) } }
    }

    /// Applies to this sender's mail from now on, and to what's in the Inbox.
    func setSender(_ address: String, _ outcome: Rule.Outcome) {
        store.setSenderRule(address, outcome: outcome)
        let ids = store.messages { $0.isInInbox && $0.from.email.lowercased() == address.lowercased() && $0.expiry?.source != .user && $0.expiry != nil }.map(\.id)
        store.update(where: { ids.contains($0.id) }) { $0.expiry = Expiry() }
        Task { await runExpiry() }
    }

    // MARK: Unsubscribing

    /// Senders being unsubscribed from right now, by address.
    private(set) var unsubscribing: Set<String> = []

    /// The ways a message offers to unsubscribe, best first.
    func waysToUnsubscribe(from m: MessageRecord) async -> [Unsubscribe] {
        // Answering junk only confirms that someone reads it.
        guard !m.isHidden, !ownAddresses.contains(m.from.email.lowercased()) else { return [] }
        let store = store
        return await Task.detached { store.part(of: m).map(Unsubscribe.ways) ?? [] }.value
    }

    func unsubscribe(from m: MessageRecord, _ ways: [Unsubscribe]) async {
        let sender = m.from.email.lowercased()
        guard !isDemo else { report("Unsubscribing isn't possible in the demo."); return }
        guard unsubscribing.insert(sender).inserted else { return }
        defer { unsubscribing.remove(sender) }
        do {
            for way in ways {
                switch way {
                case .request(let url):
                    // If the sender doesn't confirm it, the next way may still work.
                    if try await Unsubscribe.send(to: url) { return store.setUnsubscribed(sender) }
                case .mail(let to, let subject, let body):
                    guard let a = accounts.first(where: { $0.id == m.accountID }), let service = services[a.id] else { continue }
                    var message = OutgoingMessage(from: a.address)
                    message.to = [Address(email: to)]
                    message.subject = subject
                    message.body = body
                    try await service.send(message)
                    return store.setUnsubscribed(sender)
                case .page(let url):
                    // Finished in the browser, so there's no telling whether it was.
                    NSWorkspace.shared.open(url)
                    return
                }
            }
            report("\(m.from.display) didn't confirm that you're unsubscribed.")
        } catch { report("You couldn't be unsubscribed from \(m.from.display): \(error.localizedDescription)") }
    }

    // MARK: Notifications

    private func withWindow(_ action: @escaping () -> Void) {
        if openWindow == nil { onWindow.append(action) } else { action() }
    }

    func respond(to id: String, _ response: Notifier.Response) {
        guard let m = store.message(id) else { return }
        switch response {
        case .archive:
            // Not what has arrived in the conversation since: nobody has seen that.
            let ids = store.messages { $0.accountID == m.accountID && $0.threadKey == m.threadKey && $0.isInInbox && $0.received <= m.received }.map(\.id)
            change("Archive", ids) { store.archive($0) }
        case .reply:
            withWindow { [self] in
                guard let d = reply(to: m, all: false) else { return }
                NSApp.activate()
                openWindow?(id: "compose", value: open(d))
            }
        case .open:
            withWindow { [self] in
                NSApp.activate()
                openWindow?(id: "main")
                select(Place(accountID: nil, view: [MailView.inbox, .all, .junk, .trash].first { $0.contains(m) } ?? .all))
                reload()
                if let c = conversations.first(where: { $0.matching.contains { $0.id == id } }) { selection = [c.id] }
            }
        }
    }

    // MARK: Reading

    func content(of m: MessageRecord) async throws -> MIMEPart.Content {
        let data: Data
        if let local = store.body(of: m.id) { data = local }
        else if let service = services[m.accountID] { data = try await service.loadBody(m.id) }
        else { throw MailError.missing("This message hasn't been downloaded.") }
        return await Task.detached { MIMEPart.parse(data).content }.value
    }

    func respond(to invitation: Invitation, _ response: Invitation.Response, in m: MessageRecord) async throws {
        guard let service = services[m.accountID] else { throw MailError.missing("Sending isn't possible in the demo.") }
        try await service.respond(to: invitation, response, in: m.id)
    }

    /// Prints the given messages, or everything that's selected.
    func printMessages(_ messages: [MessageRecord]? = nil) async {
        let list = messages ?? selected.flatMap(\.messages)
        guard let window = NSApp.mainWindow, let first = list.first else { return NSSound.beep() }
        do {
            var pages: [(MessageRecord, MIMEPart.Content)] = []
            for m in list { pages.append((m, try await content(of: m))) }
            // Printing mustn't tell a sender what the screen kept from them.
            let loadsRemote = pages.allSatisfy { allowsImages.contains($0.id) || !MessageHTML.hasRemoteContent($1) }
            MailPrinter.print(pages, title: first.subject, loadsRemote: loadsRemote, in: window)
        } catch {
            report("Couldn't print: \(error.localizedDescription)")
        }
    }

    /// A new message makes the summary out of date.
    private func summaryKey(_ c: Conversation) -> String { c.id + "|" + c.messages.map(\.id).joined(separator: ",") }
    func summary(of c: Conversation) -> GeneratedSummary? { summaries[summaryKey(c)] }

    func summarize(_ c: Conversation) async throws {
        let messages = c.messages.filter { !$0.labels.contains(Label.drafts) }.map { m in
            (from: ownAddresses.contains(m.from.email.lowercased()) ? "You" : m.from.display,
             date: m.received.formatted(date: .abbreviated, time: .shortened), text: store.text(of: m, limit: 20_000))
        }
        summaries[summaryKey(c)] = try await Summarizer.summarize(messages, subject: c.subject)
    }

    // MARK: Writing

    func newDraft(to: String = "", subject: String = "", body: String = "") -> ComposeDraft? {
        guard let a = accounts.first(where: { $0.id == place?.accountID }) ?? accounts.first else { return nil }
        var d = ComposeDraft(message: OutgoingMessage(from: a.address), accountID: a.id)
        d.to = to
        d.message.subject = subject
        let text = NSMutableAttributedString(attributedString: RichText.plain(body))
        text.append(RichText.body(signature: signature(a.id)))
        d.text = text
        return d
    }

    func open(_ d: ComposeDraft) -> UUID { drafts[d.id] = d; return d.id }
    func draft(_ id: UUID) -> ComposeDraft? { drafts[id] }

    /// The message a reply answers: the newest one that isn't a draft.
    private func target(_ m: MessageRecord?) -> MessageRecord? {
        // With several selected, there is no telling which one is meant.
        m ?? (selected.count == 1 ? selected.first : nil).flatMap { c in c.messages.last { !$0.labels.contains(Label.drafts) } ?? c.messages.last }
    }

    func reply(to message: MessageRecord? = nil, all: Bool) -> ComposeDraft? {
        guard let m = target(message), let a = accounts.first(where: { $0.id == m.accountID }) else { return nil }
        var d = ComposeDraft(message: OutgoingMessage(from: a.address), accountID: a.id)
        let own = a.address.email.lowercased()
        let isMine = m.from.email.lowercased() == own
        let to = isMine ? m.to : (m.replyTo.isEmpty ? [m.from] : m.replyTo)
        d.to = to.map(\.full).joined(separator: ", ")
        if all {
            let taken = Set(to.map { $0.email.lowercased() } + [own])
            d.cc = ((isMine ? [] : m.to) + m.cc).filter { !taken.contains($0.email.lowercased()) }.map(\.full).joined(separator: ", ")
        }
        d.message.subject = m.subject.lowercased().hasPrefix("re:") ? m.subject : "Re: \(m.subject)"
        d.message.inReplyTo = m.messageID.isEmpty ? nil : m.messageID
        d.message.references = Array((m.references + [m.messageID]).filter { !$0.isEmpty }.suffix(20))
        let quoted = store.text(of: m, limit: 50_000).split(separator: "\n", omittingEmptySubsequences: false).map { "> \($0)" }.joined(separator: "\n")
        d.text = RichText.body(signature: signature(a.id), quoted: "\nOn \(m.received.formatted(date: .abbreviated, time: .shortened)), \(m.from.full) wrote:\n\n\(quoted)\n")
        d.replyingTo = m.id
        return d
    }

    func forward(_ message: MessageRecord? = nil) async -> ComposeDraft? {
        guard let m = target(message), let a = accounts.first(where: { $0.id == m.accountID }) else { return nil }
        var d = ComposeDraft(message: OutgoingMessage(from: a.address), accountID: a.id)
        d.message.subject = m.subject.lowercased().hasPrefix("fwd:") ? m.subject : "Fwd: \(m.subject)"
        do {
            d.message.attachments = try await content(of: m).attachments.map {
                .init(name: AttachmentFiles.name($0), type: $0.type, data: $0.decoded)
            }
        } catch { report("The attachments couldn't be included: \(error.localizedDescription)") }
        d.text = RichText.body(signature: signature(a.id), quoted: """

        Begin forwarded message:

        From: \(m.from.full)
        Subject: \(m.subject)
        Date: \(m.received.formatted(date: .long, time: .shortened))
        To: \(m.to.map(\.full).joined(separator: ", "))

        \(store.text(of: m, limit: 200_000))

        """)
        return d
    }

    func edit(draft m: MessageRecord) async -> ComposeDraft? {
        // Already on its way out: taking it back is what's meant, or it would go twice.
        if let q = outbox.items.first(where: { $0.savedDraft == m.id }) {
            if let taken = outbox.take(q.id) { return draft(from: taken) }
            NSSound.beep()   // it's being sent, as the sidebar shows
            return nil
        }
        guard let a = accounts.first(where: { $0.id == m.accountID }) else { return nil }
        do {
            _ = try await content(of: m)
            guard let raw = store.body(of: m.id) else { return nil }
            let part = MIMEPart.parse(raw), c = part.content
            var d = ComposeDraft(message: OutgoingMessage(from: a.address), accountID: a.id)
            d.to = m.to.map(\.full).joined(separator: ", ")
            d.cc = m.cc.map(\.full).joined(separator: ", ")
            d.bcc = Address.parseList(part.header("Bcc") ?? "").map(\.full).joined(separator: ", ")
            d.message.subject = m.subject
            d.text = c.html.map { RichText.attributed(html: $0) } ?? RichText.plain(PlainText.extract(part))
            d.message.references = m.references
            d.message.inReplyTo = m.references.last
            d.message.attachments = c.attachments.map { .init(name: AttachmentFiles.name($0), type: $0.type, data: $0.decoded) }
            d.savedDraft = m.id
            return d
        } catch { report(error.localizedDescription); return nil }
    }

    func signature(_ accountID: String) -> String { writing.signatures[accountID] ?? "" }

    private func finished(_ d: ComposeDraft) throws -> OutgoingMessage {
        guard let a = accounts.first(where: { $0.id == d.accountID }) else { throw MailError.missing("Choose an account to send from.") }
        var m = d.message
        m.from = a.address
        m.to = Address.parseList(d.to); m.cc = Address.parseList(d.cc); m.bcc = Address.parseList(d.bcc)
        m.body = RichText.plainText(d.text)
        m.html = RichText.isFormatted(d.text) ? RichText.html(d.text) : nil
        return m
    }

    private func service(_ accountID: String) throws -> SyncService {
        if let s = services[accountID] { return s }
        throw MailError.missing(isDemo ? "Sending and saving aren't possible in the demo." : "Its account has been removed from Expiry.")
    }

    /// Seconds a message is held back, so sending can be undone.
    static var undoDelay: Int { UserDefaults.standard.object(forKey: "undoSendDelay") as? Int ?? 10 }

    /// Hands the message to the outbox: for the time given, or for now, held back for a moment.
    func send(_ d: ComposeDraft, at date: Date? = nil) throws {
        let delay = Self.undoDelay
        let q = QueuedMessage(accountID: d.accountID, message: try finished(d), replyingTo: d.replyingTo, savedDraft: d.savedDraft,
                              sendAt: date ?? Date().addingTimeInterval(Double(delay)), isScheduled: date != nil)
        try outbox.add(q)
        drafts[d.id] = nil
        unsent.remove(d.id)
        guard date == nil, delay > 0 else { return }
        let target = NSObject()
        undoTargets[q.id] = target
        undoManager?.registerUndo(withTarget: target) { [weak self] _ in
            MainActor.assumeIsolated { if let self, let d = self.takeBack(q.id) { self.composeRequests.append(d) } }
        }
        undoManager?.setActionName("Send")
    }

    private func forgetUndo(_ id: UUID) {
        if let t = undoTargets.removeValue(forKey: id) { undoManager?.removeAllActions(withTarget: t) }
    }

    /// Undoes sending or scheduling. Returns the message to open for editing, or nil if it's too late.
    func takeBack(_ id: UUID) -> UUID? {
        guard let q = outbox.take(id) else { NSSound.beep(); return nil }
        forgetUndo(id)
        return open(draft(from: q))
    }

    private func draft(from q: QueuedMessage) -> ComposeDraft {
        func list(_ a: [Address]) -> String { a.map(\.full).joined(separator: ", ") }
        var d = ComposeDraft(message: q.message, accountID: q.accountID)
        d.to = list(q.message.to); d.cc = list(q.message.cc); d.bcc = list(q.message.bcc)
        d.text = q.message.html.map { RichText.attributed(html: $0) } ?? RichText.plain(q.message.body)
        d.message.body = ""
        d.message.html = nil
        d.replyingTo = q.replyingTo
        d.savedDraft = q.savedDraft
        d.needsSaving = true   // it is nowhere else any more
        return d
    }

    private func deliver(_ q: QueuedMessage) async throws {
        try await service(q.accountID).send(q.message, replyingTo: q.replyingTo, replacingDraft: q.savedDraft)
    }

    private func sendingFailed(_ q: QueuedMessage) {
        forgetUndo(q.id)
        // The sidebar shows it, with a button to open the message.
        guard !isDemo else { return }
        if NSApp.isActive {
            if !NSApp.windows.contains(where: { $0.isVisible && $0.identifier?.rawValue.hasPrefix("main") == true }) { openWindow?(id: "main") }
            return
        }
        tell("Message Not Sent", "“\(q.title)” wasn't sent. \(q.problem ?? "")", id: q.id.uuidString)
    }

    private static let reminder = "outbox-reminder"

    private func tell(_ title: String, _ text: String, id: String, at date: Date? = nil, then: (@Sendable () -> Void)? = nil) {
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = text
        c.sound = .default
        let trigger = date.map { UNTimeIntervalNotificationTrigger(timeInterval: max(1, $0.timeIntervalSinceNow), repeats: false) }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: c, trigger: trigger)) { _ in then?() }
    }

    /// The newest text of a message being written, for when the app quits.
    func remember(_ d: ComposeDraft) { if drafts[d.id] != nil { drafts[d.id] = d } }

    /// The app is quitting. Unfinished messages open again at the next start, without asking anything now.
    func prepareToQuit() {
        for d in unsent.compactMap({ drafts[$0] }) {
            guard let m = try? finished(d) else { continue }
            var q = QueuedMessage(accountID: d.accountID, message: m, replyingTo: d.replyingTo, savedDraft: d.savedDraft, sendAt: .now, isScheduled: false)
            q.state = .editing
            try? outbox.add(q)
        }
        guard !isDemo else { return }
        // Messages only go out while the app is open, so say so when it matters: now, or when the next one is due.
        let left = outbox.pending.count
        guard left > 0 || !outbox.scheduled.isEmpty else { return }
        let isStored = DispatchSemaphore(value: 0)
        if left > 0 {
            tell("Message Not Sent Yet", "The mail server couldn't be reached. Open Expiry to try again.", id: Self.reminder) { isStored.signal() }
        } else if let next = outbox.scheduled.first {
            tell("Scheduled Message Is Due", "Open Expiry to send “\(next.title)”.", id: Self.reminder, at: next.sendAt) { isStored.signal() }
        }
        _ = isStored.wait(timeout: .now() + 1)
    }

    /// Brings the address suggestions up to date. Asks for access to Contacts the first time.
    func loadAddressBook() async {
        let messages = store.allMessages(), own = ownAddresses
        addressBook = await Task.detached { AddressBook(messages: messages, own: own) }.value
        guard !isDemo else { return }
        let contacts = await ContactAddresses.load()
        if !contacts.isEmpty { addressBook = await Task.detached { AddressBook(messages: messages, contacts: contacts, own: own) }.value }
    }

    /// Closing a message that wasn't sent keeps it in Drafts, as Gmail does.
    func keep(_ d: ComposeDraft) async {
        drafts[d.id] = d   // until it's saved: quitting meanwhile keeps it for the next start
        notices.removeAll { $0.draft == d.id }
        do {
            try await service(d.accountID).saveDraft(try finished(d), replacing: d.savedDraft)
            drafts[d.id] = nil
            unsent.remove(d.id)
            await sync(d.accountID)
        } catch {
            var d = d
            d.needsSaving = true
            drafts[d.id] = d
            report("“\(d.message.subject)” couldn't be saved to Drafts: \(error.localizedDescription)", draft: d.id)
        }
    }

    // MARK: Accounts

    func add(_ a: Account, password: String) async throws {
        guard !accounts.contains(where: { $0.username.lowercased() == a.username.lowercased() && $0.imap.host == a.imap.host }) else {
            throw MailError.missing("This account has already been added.")
        }
        var a = a
        if accounts.contains(where: { $0.label == a.label }) { a.label = a.address.email }
        try await SyncService.verify(a, password: password)
        try Keychain.set(password, for: a.id)
        store.saveAccount(a)
        reload()
        startSync(a)
    }

    func remove(_ a: Account) {
        loops.removeValue(forKey: a.id)?.forEach { $0.cancel() }
        let service = services.removeValue(forKey: a.id)
        Task { await service?.disconnect() }
        Keychain.remove(a.id)
        store.removeAccount(a.id)
        writing.signatures[a.id] = nil
        problems[a.id] = nil
        if place?.accountID == a.id { place = Place(accountID: nil, view: .inbox) }
        reload()
    }
}

private extension Conversation {
    var hasDate: Bool { latest.expiry?.category == .dated }
}
