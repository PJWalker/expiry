import MailCore
import SwiftUI

/// Mail's three columns: mailboxes, message list, message.
struct MainView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.undoManager) private var undoManager
    @Environment(\.openWindow) private var openWindow
    @State private var showsAddAccount = false

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            SidebarView(showsAddAccount: $showsAddAccount)
                .navigationSplitViewColumnWidth(min: 170, ideal: 210, max: 320)
        } content: {
            ConversationListView()
                .navigationSplitViewColumnWidth(min: 280, ideal: 350, max: 560)
        } detail: {
            DetailView()
        }
        .searchable(text: $model.search, placement: .toolbar, prompt: "Search")
        .onSubmit(of: .search) { Task { await model.searchServer() } }
        .onAppear {
            model.undoManager = undoManager
            if model.accounts.isEmpty { showsAddAccount = true }
        }
        .onChange(of: undoManager) { model.undoManager = undoManager }
        .focusedSceneValue(\.isMailWindow, true)
        .onOpenURL(perform: compose)
        .sheet(isPresented: $showsAddAccount) { AddAccountView() }
        .sheet(item: $model.datePrompt) { DatePromptView(prompt: $0) }
        .alert("Something went wrong", isPresented: Binding(get: { model.alert != nil }, set: { if !$0 { model.alert = nil } })) {
            if !model.unsaved.isEmpty {
                Button("Reopen Message") {
                    model.unsaved.forEach { openWindow(id: "compose", value: $0) }
                    model.unsaved = []
                }
            }
            Button("OK", role: .cancel) {}
        } message: { Text(model.alert ?? "") }
    }

    /// mailto: links
    private func compose(_ url: URL) {
        guard url.scheme?.lowercased() == "mailto", let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return }
        func item(_ n: String) -> String { parts.queryItems?.first { $0.name.lowercased() == n }?.value ?? "" }
        if let d = model.newDraft(to: parts.path, subject: item("subject"), body: item("body")) {
            openWindow(id: "compose", value: model.open(d))
        }
    }
}

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @Binding var showsAddAccount: Bool
    @AppStorage("collapsedAccounts") private var collapsed = ""

    var body: some View {
        @Bindable var model = model
        List(selection: $model.place) {
            Section("Favorites") {
                ForEach([MailView.inbox, .flagged, .due, .drafts, .sent], id: \.self) { row(nil, $0) }
            }
            Section("Expiry") {
                row(nil, .expiring)
                row(nil, .expired)
            }
            ForEach(model.accounts) { a in
                Section(a.label, isExpanded: expanded(a.id)) {
                    ForEach([MailView.inbox, .drafts, .sent, .all, .junk, .trash], id: \.self) { row(a.id, $0) }
                    let labels = model.labels(of: a.id)
                    if !labels.isEmpty {
                        // Nested labels are indented under their parent, as in Gmail.
                        ForEach(labels, id: \.self) { row(a.id, .label($0)) }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) { status }
    }

    private func expanded(_ id: String) -> Binding<Bool> {
        Binding(get: { !collapsed.contains(id) },
                set: { collapsed = $0 ? collapsed.replacingOccurrences(of: id, with: "") : collapsed + id })
    }

    private func row(_ account: String?, _ view: MailView) -> some View {
        let place = AppModel.Place(accountID: account, view: view)
        var title = view.title, depth = 0
        if case .label(let l) = view {
            let parts = l.split(separator: "/")
            title = parts.last.map(String.init) ?? l
            depth = max(0, parts.count - 1)
        }
        if account == nil, view == .inbox { title = "All Inboxes" }
        return Label(title, systemImage: view.icon)
            .padding(.leading, CGFloat(depth) * 12)
            .badge(model.counts[place] ?? 0)
            .tag(place)
            .help(view.title)
            .dropDestination(for: String.self) { ids, _ in _ = model.drop(ids, on: place) }
    }

    @ViewBuilder private var status: some View {
        VStack(alignment: .leading, spacing: 4) {
            if model.accounts.isEmpty {
                Button("Add Account…") { showsAddAccount = true }
            }
            ForEach(model.problems.sorted { $0.key < $1.key }, id: \.key) { key, text in
                let name = model.accounts.first { $0.id == key }?.label
                Label(name.map { "\($0): \(text)" } ?? text, systemImage: "exclamationmark.triangle")
                    .lineLimit(3).help(text)
            }
            if !model.syncing.isEmpty { Text("Checking for mail…") }
            else if model.isAssessing { Text("Assessing new mail…") }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14).padding(.vertical, 8)
    }
}

struct ConversationListView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        @Bindable var model = model
        ScrollViewReader { scroll in
            List(selection: $model.selection) {
                ForEach(model.conversations) { c in
                    ConversationRow(conversation: c)
                        .tag(c.id)
                        .draggable(c.id)
                        .swipeActions(edge: .leading) {
                            Button(c.isUnread ? "Read" : "Unread", systemImage: c.isUnread ? "envelope.open" : "envelope.badge") { model.toggleRead([c]) }
                                .tint(.blue)
                        }
                        .swipeActions(edge: .trailing) {
                            if c.messages.contains(where: \.isInInbox) {
                                Button("Archive", systemImage: "archivebox") { model.archive([c]) }.tint(.purple)
                            } else {
                                Button("Inbox", systemImage: "tray.and.arrow.down") { model.moveToInbox([c]) }.tint(.blue)
                            }
                            Button(c.isFlagged ? "Unflag" : "Flag", systemImage: "flag") { model.toggleFlag([c]) }.tint(.orange)
                            Button("Delete", systemImage: "trash") { model.trash([c]) }.tint(.red)
                        }
                }
                if model.place != nil, !model.accounts.isEmpty, model.place?.view != .due, model.place?.view != .expiring {
                    HStack {
                        Spacer()
                        if !model.search.isEmpty, model.serverSearch != model.search {
                            Button("Search on Server") { Task { await model.searchServer() } }
                        } else {
                            Button("Load Older Mail") { Task { await model.loadOlder() } }
                        }
                        Spacer()
                    }
                    .buttonStyle(.link).font(.caption).padding(.vertical, 6)
                    .selectionDisabled()
                }
            }
            .listStyle(.inset)
            .contextMenu(forSelectionType: String.self) { ids in
                let cs = model.conversations.filter { ids.contains($0.id) }
                if !cs.isEmpty { ConversationMenu(conversations: cs) }
            } primaryAction: { ids in
                // Double-clicking a draft opens it for editing.
                guard let m = model.conversations.first(where: { ids.contains($0.id) })?.latest, m.labels.contains(Label.drafts) else { return }
                Task { if let d = await model.edit(draft: m) { openWindow(id: "compose", value: model.open(d)) } }
            }
            .onDeleteCommand { model.trash() }
            .onChange(of: model.selection) { if let s = model.selection.first, model.selection.count == 1 { scroll.scrollTo(s) } }
            .overlay {
                if model.conversations.isEmpty {
                    if !model.search.isEmpty { ContentUnavailableView.search(text: model.search) }
                    else { ContentUnavailableView(empty, systemImage: model.place?.view.icon ?? "tray") }
                }
            }
        }
        .navigationTitle(title)
        .navigationSubtitle(subtitle)
        .toolbar {
            ToolbarItem {
                Button { Task { await model.refresh(full: true) } } label: { Label("Get Mail", systemImage: "arrow.clockwise") }
                    .help("Get all new mail").disabled(!model.syncing.isEmpty)
            }
        }
    }

    private var empty: String {
        switch model.place?.view {
        case .expiring: "Nothing is due to expire"
        case .expired: "Nothing has expired"
        case .due: "No due dates"
        case .inbox: "Inbox is empty"
        default: "No Messages"
        }
    }

    private var title: String {
        guard let p = model.place else { return "Expiry" }
        return p.accountID == nil && p.view == .inbox ? "All Inboxes" : p.view.title
    }

    private var subtitle: String {
        let unread = model.conversations.filter(\.isUnread).count
        let n = model.conversations.count
        return "\(n) \(n == 1 ? "conversation" : "conversations")" + (unread == 0 ? "" : ", \(unread) unread")
    }
}

struct ConversationRow: View {
    @Environment(AppModel.self) private var model
    let conversation: Conversation

    var body: some View {
        let c = conversation
        HStack(alignment: .top, spacing: 6) {
            Circle().fill(c.isUnread ? Color.accentColor : .clear).frame(width: 8, height: 8).padding(.top, 5)
                .accessibilityLabel(c.isUnread ? "Unread" : "")
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(who).fontWeight(.semibold).lineLimit(1)
                    if c.messages.count > 1 {
                        Text("\(c.messages.count)").font(.caption).foregroundStyle(.secondary)
                            .accessibilityLabel("\(c.messages.count) messages")
                    }
                    Spacer(minLength: 4)
                    if c.hasAttachments { Image(systemName: "paperclip").accessibilityLabel("Has attachments") }
                    if c.isFlagged { Image(systemName: "flag.fill").foregroundStyle(.orange).accessibilityLabel("Flagged") }
                    Text(Dates.list(c.latest.received))
                }
                .font(.body).imageScale(.small)
                .foregroundStyle(.primary, .secondary)
                HStack(spacing: 4) {
                    Text(c.subject).lineLimit(1)
                    Spacer(minLength: 4)
                    // Quiet by design: the list should look like any other inbox.
                    if let due = c.due {
                        Label(Dates.day(due), systemImage: "calendar").labelStyle(Compact()).help("Due \(Dates.day(due))")
                    } else if let at = c.expiresAt {
                        Label(Dates.remaining(until: at), systemImage: "hourglass").labelStyle(Compact()).help("Expires \(Dates.full(at))")
                    }
                }
                HStack(alignment: .top, spacing: 4) {
                    ForEach(c.userLabels.prefix(2), id: \.self) { l in
                        Text(l.split(separator: "/").last.map(String.init) ?? l).font(.caption2).lineLimit(1)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(.quaternary, in: .rect(cornerRadius: 4))
                    }
                    Text(c.latest.snippet.isEmpty ? " " : c.latest.snippet).lineLimit(2).foregroundStyle(.secondary)
                }
                .font(.callout)
            }
        }
        .padding(.vertical, 4)
    }

    private var who: String {
        let c = conversation
        if model.place?.view == .sent || model.place?.view == .drafts {
            let to = c.latest.to.map(\.display).joined(separator: ", ")
            return to.isEmpty ? "(No Recipient)" : "To: \(to)"
        }
        return c.participants(excluding: model.ownAddresses)
    }

    private struct Compact: LabelStyle {
        func makeBody(configuration: Configuration) -> some View {
            HStack(spacing: 2) { configuration.icon.imageScale(.small); configuration.title }
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

enum Dates {
    static func list(_ d: Date) -> String {
        if Calendar.current.isDateInToday(d) { return d.formatted(date: .omitted, time: .shortened) }
        if Calendar.current.isDateInYesterday(d) { return "Yesterday" }
        return d.formatted(date: .numeric, time: .omitted)
    }
    static func day(_ d: Date) -> String {
        if Calendar.current.isDateInToday(d) { return "Today" }
        if Calendar.current.isDateInTomorrow(d) { return "Tomorrow" }
        return d.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
    }
    static func full(_ d: Date) -> String { "\(day(d)) at \(d.formatted(date: .omitted, time: .shortened))" }
    static func remaining(until d: Date) -> String {
        let hours = d.timeIntervalSinceNow / 3600
        if hours < 1 { return "<1h" }
        return hours < 48 ? "\(Int(hours))h" : "\(Int(hours / 24))d"
    }
}

/// Right-click menu, in Mail's order.
struct ConversationMenu: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    let conversations: [Conversation]

    var body: some View {
        let cs = conversations
        if cs.count == 1 {
            Button("Reply") { open(model.reply(to: cs[0].latest, all: false)) }
            Button("Reply All") { open(model.reply(to: cs[0].latest, all: true)) }
            Button("Forward") { Task { open(await model.forward(cs[0].latest)) } }
            Divider()
        }
        Button(cs.contains(where: \.isUnread) ? "Mark as Read" : "Mark as Unread") { model.toggleRead(cs) }
        Button(cs.allSatisfy(\.isFlagged) ? "Unflag" : "Flag") { model.toggleFlag(cs) }
        Button(model.selectionIsJunk ? "Not Junk" : "Move to Junk") { model.junk(cs) }
        Divider()
        Menu("Expiry") { ExpiryMenu(conversations: cs) }
        Menu("Due Date") { DueMenu(conversations: cs) }
        LabelMenus(conversations: cs)
        Divider()
        if cs.contains(where: { $0.messages.contains(where: \.isInInbox) }) {
            Button("Archive") { model.archive(cs) }
        } else {
            Button("Move to Inbox") { model.moveToInbox(cs) }
        }
        Button("Delete") { model.trash(cs) }
    }

    private func open(_ d: ComposeDraft?) { if let d { openWindow(id: "compose", value: model.open(d)) } }
}

/// The user's override of when messages expire.
struct ExpiryMenu: View {
    @Environment(AppModel.self) private var model
    let conversations: [Conversation]

    var body: some View {
        Button("Expire After a Day") { model.setExpiry(conversations, .fleeting) }
        Button("Expire After a Date…") { model.datePrompt = DatePrompt(kind: .expiry, conversations: conversations) }
        Button("Never Expire") { model.setExpiry(conversations, .needsAttention) }
        Button("Decide Automatically") { model.setExpiry(conversations, .unassessed) }
        if let sender = conversations.first?.latest.from, conversations.allSatisfy({ $0.latest.from.email == sender.email }),
           !model.ownAddresses.contains(sender.email.lowercased()) {
            Divider()
            Section("Always for \(sender.display)") {
                Button("Expire After a Day") { model.setSender(sender.email, .fleeting) }
                Button("Never Expire") { model.setSender(sender.email, .keep) }
            }
        }
    }
}

struct DueMenu: View {
    @Environment(AppModel.self) private var model
    let conversations: [Conversation]

    var body: some View {
        Button("Today") { set(0) }
        Button("Tomorrow") { set(1) }
        Button("In a Week") { set(7) }
        Button("Other…") { model.datePrompt = DatePrompt(kind: .due, conversations: conversations) }
        if conversations.contains(where: { $0.due != nil }) {
            Divider()
            Button("Remove Due Date") { model.setDue(conversations, nil) }
        }
    }

    private func set(_ days: Int) {
        let cal = Calendar.current
        model.setDue(conversations, cal.date(byAdding: .day, value: days, to: cal.startOfDay(for: .now)))
    }
}

/// "Label" and "Move to", for one account at a time.
struct LabelMenus: View {
    @Environment(AppModel.self) private var model
    let conversations: [Conversation]

    var body: some View {
        if let account = conversations.first?.accountID, conversations.allSatisfy({ $0.accountID == account }) {
            let labels = model.labels(of: account)
            if model.isGmail(account) {
                Menu("Label") {
                    ForEach(labels, id: \.self) { l in
                        Toggle(l, isOn: Binding(get: { conversations.allSatisfy { $0.userLabels.contains(l) } },
                                                set: { model.setLabel(l, on: $0, conversations) }))
                    }
                }.disabled(labels.isEmpty)
            }
            Menu("Move to") {
                ForEach(labels, id: \.self) { l in Button(l) { model.move(conversations, to: l) } }
                if !labels.isEmpty { Divider() }
                Button(model.isGmail(account) ? "New Label…" : "New Folder…") { newLabel(account) }
            }
        }
    }

    private func newLabel(_ account: String) {
        let a = NSAlert(), field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        a.messageText = model.isGmail(account) ? "New Label" : "New Folder"
        a.accessoryView = field
        a.addButton(withTitle: "Create")
        a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = field
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        Task { await model.createLabel(name, accountID: account, then: conversations) }
    }
}

struct DatePromptView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let prompt: DatePrompt
    @State private var date = Calendar.current.startOfDay(for: .now).addingTimeInterval(86_400)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(prompt.kind == .due ? "Due Date" : "Expire After").font(.headline)
            DatePicker("", selection: $date, in: Calendar.current.startOfDay(for: .now)..., displayedComponents: .date)
                .datePickerStyle(.graphical).labelsHidden()
            Text(prompt.kind == .due ? "Messages with a due date never expire." : "Archived at the end of the day after this date.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Set") {
                    if prompt.kind == .due { model.setDue(prompt.conversations, date) }
                    else { model.setExpiry(prompt.conversations, .dated, until: date) }
                    dismiss()
                }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .fixedSize()
    }
}
