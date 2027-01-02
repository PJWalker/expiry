import MailCore
import SwiftUI

/// Mail's three columns, drawn flat: the sidebar runs up to the top of the window beside one slim toolbar.
struct MainView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.undoManager) private var undoManager
    @Environment(\.openWindow) private var openWindow
    @State private var showsAddAccount = false
    @AppStorage("sidebarWidth") private var sidebarWidth = 190.0
    @AppStorage("listWidth") private var listWidth = 330.0

    var body: some View {
        GeometryReader { window in
            let top = window.safeAreaInsets.top
            // Whole points, or the lines between the columns blur and don't meet their ends in the toolbar.
            let sidebar = sidebarWidth.rounded()
            // In a narrow window the list gives way, so the message stays readable.
            let widest = min(560, max(260, window.size.width - sidebar - 325))
            let list = min(listWidth, widest).rounded(.down)
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    SidebarView()
                    ActivityView(showsAddAccount: $showsAddAccount)
                }
                .frame(width: sidebar).background(Style.sidebar)
                .modifier(ToolbarFade(height: top, color: Style.sidebar, width: window.size.width, items: model.toolbarItems))
                ColumnDivider(width: $sidebarWidth, range: 185...320).ignoresSafeArea(edges: .top)
                ConversationListView().frame(width: list).background(Style.content)
                    .modifier(ToolbarFade(height: top, color: Style.content, width: window.size.width, items: model.toolbarItems))
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.listColumn = $0 }
                ColumnDivider(width: Binding(get: { list }, set: { listWidth = $0 }), range: 260...widest).ignoresSafeArea(edges: .top)
                DetailView().frame(maxWidth: .infinity, maxHeight: .infinity).background(Style.content)
            }
            // An action dragged out of a message's header to anywhere else goes away.
            .dropDestination(for: String.self, isEnabled: model.actions.isCustomizing) { dragged, _ in
                if let d = dragged.first { _ = model.actions.dropOutside(d) }
            }
            .background { ToolbarBlur(height: top, width: window.size.width, lines: [sidebar, sidebar + 1 + list], items: model.toolbarItems) }
        }
        .navigationTitle(model.placeTitle)
        .toolbar { MailToolbar() }
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .onAppear {
            model.undoManager = undoManager
            model.openWindow = openWindow
            if model.accounts.isEmpty { showsAddAccount = true }
        }
        .onChange(of: undoManager) { model.undoManager = undoManager }
        .focusedSceneValue(\.isMailWindow, true)
        .onOpenURL(perform: compose)
        .onChange(of: model.composeRequests, initial: true) {
            let ids = model.composeRequests
            guard !ids.isEmpty else { return }
            model.composeRequests = []
            ids.forEach { openWindow(id: "compose", value: $0) }
        }
        .sheet(isPresented: $showsAddAccount) { AddAccountView() }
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
    @AppStorage("collapsedAccounts") private var collapsed = ""
    @FocusState private var isFocused: Bool

    private struct Group: Identifiable {
        var id: String
        var title: String
        var places: [AppModel.Place]
    }

    private var groups: [Group] {
        func places(_ account: String?, _ views: [MailView]) -> [AppModel.Place] { views.map { .init(accountID: account, view: $0) } }
        return [Group(id: "favorites", title: "Favorites", places: places(nil, [.inbox, .flagged, .due, .snoozed, .drafts, .sent])),
                Group(id: "expiry", title: "Expiry", places: places(nil, [.expiring, .expired]))]
            + model.accounts.map { a in
                Group(id: a.id, title: a.label, places: places(a.id, [.inbox, .drafts, .sent, .all, .junk, .trash] + model.labels(of: a.id).map(MailView.label)))
            }
    }

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(groups) { g in
                        SidebarHeading(title: g.title, isOpen: isOpen(g.id)) { toggle(g.id) }
                        if isOpen(g.id) {
                            ForEach(g.places, id: \.self) { p in
                                SidebarRow(place: p, isSelected: model.place == p, isFocused: isFocused) {
                                    model.select(p)
                                    isFocused = true
                                }
                                .id(p)
                            }
                            if g.id == "favorites" { ScheduledRow() }
                        }
                    }
                }
                .padding(.horizontal, 8).padding(.bottom, 8)
            }
            .scrollBounceBehavior(.basedOnSize)
            .focusable().focusEffectDisabled().focused($isFocused)
            .onMoveCommand { direction in
                let all = groups.filter { isOpen($0.id) }.flatMap(\.places)
                guard direction == .up || direction == .down else { return }
                let i = all.firstIndex { $0 == model.place }.map { $0 + (direction == .up ? -1 : 1) } ?? 0
                guard all.indices.contains(i) else { return }
                model.select(all[i])
                scroll.scrollTo(all[i])
            }
        }
    }

    private func isOpen(_ id: String) -> Bool { !collapsed.contains(id) }
    private func toggle(_ id: String) { collapsed = isOpen(id) ? collapsed + id : collapsed.replacingOccurrences(of: id, with: "") }
}

private struct SidebarHeading: View {
    let title: String
    let isOpen: Bool
    let toggle: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: toggle) {
            HStack {
                Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary).lineLimit(1)
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(isOpen ? 90 : 0)).opacity(isHovered || !isOpen ? 1 : 0)
            }
            .padding(.horizontal, 8)
            .frame(height: 19).padding(.top, 9)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityLabel(title).accessibilityValue(isOpen ? "Expanded" : "Collapsed").accessibilityAddTraits(.isHeader)
    }
}

private struct SidebarRow: View {
    @Environment(AppModel.self) private var model
    let place: AppModel.Place
    let isSelected: Bool
    let isFocused: Bool
    let select: () -> Void
    @State private var isTarget = false

    var body: some View {
        var title = place.view.title, depth = 0
        if case .label(let l) = place.view {
            // Nested labels are indented under their parent, as in Gmail.
            let parts = l.split(separator: "/")
            title = parts.last.map(String.init) ?? l
            depth = max(0, parts.count - 1)
        }
        if place.accountID == nil, place.view == .inbox { title = "All Inboxes" }
        let count = model.counts[place] ?? 0
        return Button(action: select) {
            HStack(spacing: 6) {
                Image(systemName: place.view.icon).font(.system(size: 13)).frame(width: 18)
                Text(title).font(.system(size: 13)).lineLimit(1)
                Spacer(minLength: 4)
                if count > 0 { Text("\(count)").font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary) }
            }
            .padding(.leading, 8 + CGFloat(depth) * 12).padding(.trailing, 8)
            .frame(height: Style.sidebarRow)
            .background(isTarget ? Style.selection.opacity(0.25) : isSelected ? Style.on : .clear, in: .rect(cornerRadius: Style.radius))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(place.view.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .dropDestination(for: String.self) { ids, _ in model.drop(ids, on: place) } isTargeted: { isTarget = $0 }
    }
}

/// What the app is doing, and what went wrong, at the bottom of the sidebar. Takes no space when there is nothing to say.
struct ActivityView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Binding var showsAddAccount: Bool
    @State private var activities: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if model.accounts.isEmpty { Button("Add Account…") { showsAddAccount = true }.buttonStyle(.link) }
            ForEach(problems, id: \.self) { p in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle").frame(width: 14)
                    Text(p).lineLimit(3).help(p)
                }
            }
            OutboxActivity()
            ForEach(model.notices) { n in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle").frame(width: 14)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(n.text).lineLimit(5).help(n.text)
                        if let id = n.draft {
                            Button("Reopen Message") {
                                model.close(n)
                                openWindow(id: "compose", value: id)
                            }.buttonStyle(.link)
                        }
                    }
                    Spacer(minLength: 0)
                    // The only way back to an unsaved message mustn't be closed by accident.
                    if n.draft == nil {
                        Button { model.close(n) } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)).contentShape(.rect) }
                            .buttonStyle(.plain).help("Close").accessibilityLabel("Close")
                    }
                }
            }
            ForEach(activities, id: \.self) { a in
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini).frame(width: 14)
                    Text(a).lineLimit(1)
                }
            }
        }
        .font(.system(size: 11)).foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14).padding(.vertical, isEmpty ? 0 : 8)
        .overlay(alignment: .top) { if !isEmpty { HLine() } }
        .animation(.easeOut(duration: 0.2), value: activities)
        .animation(.easeOut(duration: 0.2), value: problems)
        .animation(.easeOut(duration: 0.2), value: model.notices.map(\.id))
        .task(id: running) {
            // Most checks take a moment. Showing those would only flicker.
            if !running.isEmpty, activities.isEmpty { try? await Task.sleep(for: .seconds(0.4)) }
            if !Task.isCancelled { activities = running }
        }
    }

    private var isEmpty: Bool { !model.accounts.isEmpty && problems.isEmpty && model.notices.isEmpty && activities.isEmpty
        && model.outbox.pending.isEmpty && model.outbox.failed.isEmpty }

    private var running: [String] {
        (model.syncing.isEmpty ? [] : ["Checking for mail…"]) + (model.isAssessing ? ["Assessing new mail…"] : [])
    }

    private var problems: [String] {
        model.problems.sorted { $0.key < $1.key }.map { key, text in
            model.accounts.first { $0.id == key }.map { "\($0.label): \(text)" } ?? text
        }
    }
}

struct ConversationListView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.controlActiveState) private var activeState
    @FocusState private var isFocused: Bool
    @State private var pull = Pull()
    @State private var isRefreshing = false

    var body: some View {
        ScrollViewReader { scroll in
            // Its popover needs the row on screen.
            list.onChange(of: model.prompt?.id) { if let p = model.prompt { scroll.scrollTo(p.row) } }
        }
    }

    private var list: some View {
        @Bindable var model = model
        return List(selection: $model.selection) {
            if isRefreshing {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 28)
                    .listRowInsets(EdgeInsets()).listRowSeparator(.hidden).listRowBackground(Color.clear).selectionDisabled()
                    .accessibilityLabel("Checking for mail")
            }
            ForEach(model.groups) { g in
                let hasHeading = model.hasHeading(g), isOpen = model.isOpen(g)
                if hasHeading {
                    flat(GroupHeading(group: g, sender: model.grouping == .sender ? g.conversations.first.map { model.correspondent($0) } : nil,
                                      isOpen: isOpen, isStrong: isStrong(g.id)) {
                        model.toggleGroup(g.id)
                        isFocused = true
                    }, id: g.id, hasLine: !isOpen)
                    .draggable(g.id)
                }
                if isOpen { ForEach(g.conversations) { row($0, indent: hasHeading ? 12 : 0) } }
            }
            if model.place != nil, !model.accounts.isEmpty, model.place?.view != .due, model.place?.view != .snoozed, model.place?.view != .expiring {
                Group {
                    if !model.search.isEmpty, model.serverSearch != model.search.trimmingCharacters(in: .whitespaces) {
                        Button("Search on Server") { Task { await model.searchServer() } }
                    } else {
                        Button("Load Older Mail") { Task { await model.loadOlder() } }
                    }
                }
                .buttonStyle(.link).font(.system(size: 11))
                .frame(maxWidth: .infinity, minHeight: 28)
                .listRowSeparator(.hidden)
                .selectionDisabled()
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 24)
        .background(FlatTable(selection: model.selection))
        .background(PullToRefresh(pull: pull, refresh: refresh))
        .overlay(alignment: .top) { if !isRefreshing { PullIndicator(pull: pull).transition(.identity) } }
        .accessibilityAction(named: "Get New Mail", refresh)
        .focused($isFocused)
        .onAppear { isFocused = true }
        .onKeyPress(.rightArrow) { model.unfold(true) ? .handled : .ignored }
        .onKeyPress(.leftArrow) { model.unfold(false) ? .handled : .ignored }
        .contextMenu(forSelectionType: String.self) { ids in
            let cs = model.conversations(in: ids)
            if !cs.isEmpty { ConversationMenu(conversations: cs) }
        } primaryAction: { ids in
            if let id = ids.first, ids.count == 1, let g = model.groups.first(where: { $0.id == id }), model.hasHeading(g) { return model.toggleGroup(id) }
            // Double-clicking a draft opens it for editing.
            guard let m = model.conversations.first(where: { ids.contains($0.id) })?.latest, m.labels.contains(Label.drafts) else { return }
            Task { if let d = await model.edit(draft: m) { openWindow(id: "compose", value: model.open(d)) } }
        }
        .onDeleteCommand { model.trash() }
        .overlay {
            if model.conversations.isEmpty {
                Text(model.search.isEmpty ? empty : "No results for “\(model.search)”")
                    .font(.system(size: 13)).foregroundStyle(.secondary).multilineTextAlignment(.center).padding()
            }
        }
    }

    private func refresh() {
        guard !isRefreshing, !model.accounts.isEmpty else { return }
        withAnimation { isRefreshing = true }
        Task {
            await model.refresh(full: true)
            withAnimation { isRefreshing = false }
        }
    }

    private func isStrong(_ id: String) -> Bool { model.selection.contains(id) && isFocused && activeState == .key }

    /// A selectable row without the list's own decoration, with a hairline below.
    private func flat(_ content: some View, id: String, hasLine: Bool = true) -> some View {
        content
            .overlay(alignment: .bottom) { if hasLine { HLine().padding(.leading, 24).padding(.trailing, 14) } }
            .tag(id)
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(
                RoundedRectangle(cornerRadius: Style.radius)
                    .fill(isStrong(id) ? Style.selection : model.selection.contains(id) ? Style.quietSelection : .clear)
                    .padding(.horizontal, 6))
            .popover(item: Binding(get: { model.prompt?.row == id ? model.prompt : nil },
                                   set: { if $0 == nil, model.prompt?.row == id { model.prompt = nil } }), arrowEdge: .trailing) { PromptView(prompt: $0) }
    }

    private func row(_ c: Conversation, indent: CGFloat) -> some View {
        flat(ConversationRow(conversation: c, isStrong: isStrong(c.id)).padding(.leading, indent), id: c.id)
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

    private var empty: String {
        switch model.place?.view {
        case .expiring: "Nothing is due to expire"
        case .expired: "Nothing has expired"
        case .due: "No due dates"
        case .snoozed: "Nothing is snoozed"
        case .inbox: "Inbox is empty"
        default: "No messages"
        }
    }
}

/// A sender, day or label. Folded, it lists its newest subjects; open, it is one line above its messages.
/// Selecting it shows all its mail. The arrow or a double-click unfolds it.
struct GroupHeading: View {
    let group: ConversationGroup
    /// Only when grouping by sender.
    let sender: Address?
    let isOpen: Bool
    /// On the accent-coloured selection, text turns white.
    let isStrong: Bool
    let toggle: () -> Void

    var body: some View {
        let main = isStrong ? Color.white : .primary
        let recent = isOpen ? [] : group.mostRecent(3), more = group.conversations.count - recent.count
        HStack(alignment: .top, spacing: 0) {
            Button(action: toggle) {
                Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold))
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
                    // Level with the middle of the avatar, or of the title if there is none.
                    .frame(width: 20, height: sender == nil || isOpen ? 16 : 34).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isOpen ? "Fold \(group.title)" : "Unfold \(group.title)")
            if let sender { AvatarView(sender: sender, size: isOpen ? 16 : 32).padding(.top, isOpen ? 0 : 1).padding(.trailing, isOpen ? 6 : 8) }
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(group.title).font(.system(size: 13, weight: group.unread > 0 ? .semibold : .regular)).foregroundStyle(main).lineLimit(1)
                    if isOpen { Text("\(group.conversations.count)") }
                    Spacer(minLength: 4)
                    Text(Dates.list(group.newest)).monospacedDigit().fixedSize()
                }
                ForEach(recent) { c in
                    Text(c.subject).font(.system(size: 12, weight: c.isUnread ? .semibold : .regular)).foregroundStyle(main).lineLimit(1)
                }
                if !isOpen, more > 0 { Text("\(more) more \(more == 1 ? "message" : "messages")…") }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(group.title), \(group.conversations.count) conversations, \(group.unread) unread")
            .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
        }
        .font(.system(size: 11)).foregroundStyle(isStrong ? Color.white.opacity(0.8) : .secondary)
        .padding(.leading, 4).padding(.trailing, 14).padding(.vertical, 5)
        .contentShape(.rect)
    }
}

/// How the list is grouped and sorted. In the toolbar and the View menu.
struct ArrangeMenu: View {
    @Bindable var model: AppModel

    var body: some View {
        Picker("Group By", selection: $model.grouping) { ForEach(ListGrouping.allCases, id: \.self) { Text($0.title).tag($0) } }
        Picker("Sort By", selection: $model.sort) { ForEach(ListSort.allCases, id: \.self) { Text($0.title).tag($0) } }
    }
}

/// Five lines: who and when, the subject, then three of the text.
struct ConversationRow: View {
    @Environment(AppModel.self) private var model
    let conversation: Conversation
    /// On the accent-coloured selection, text turns white.
    let isStrong: Bool

    var body: some View {
        let c = conversation
        let main = isStrong ? Color.white : .primary
        HStack(alignment: .top, spacing: 0) {
            // As tall as the avatar, to be level with its middle.
            Circle().fill(c.isUnread ? (isStrong ? .white : Color.accentColor) : .clear).frame(width: 8, height: 8)
                .frame(width: 12, height: 32, alignment: .leading).padding(.top, 1)
                .accessibilityLabel(c.isUnread ? "Unread" : "").accessibilityHidden(!c.isUnread)
            AvatarView(sender: model.correspondent(c)).padding(.top, 1).padding(.trailing, 8)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(who).font(.system(size: 13, weight: c.isUnread ? .semibold : .regular)).foregroundStyle(main).lineLimit(1)
                    if c.messages.count > 1 { Text("\(c.messages.count)").accessibilityLabel("\(c.messages.count) messages") }
                    Spacer(minLength: 4)
                    if c.hasAttachments { Image(systemName: "paperclip").accessibilityLabel("Has attachments") }
                    if c.isFlagged {
                        Image(systemName: "flag.fill").foregroundStyle(isStrong ? .white : .orange).accessibilityLabel("Flagged")
                    }
                    Text(Dates.list(c.arrived)).monospacedDigit().fixedSize()
                }
                HStack(spacing: 4) {
                    ForEach(c.userLabels.prefix(2), id: \.self) { l in
                        Text(l.split(separator: "/").last.map(String.init) ?? l).font(.system(size: 10)).lineLimit(1).fixedSize()
                            .padding(.horizontal, 4)
                            .background(isStrong ? Color.white.opacity(0.2) : Style.on, in: .rect(cornerRadius: 3))
                    }
                    Text(c.subject).font(.system(size: 12)).foregroundStyle(main).lineLimit(1)
                    Spacer(minLength: 4)
                    expiryHint
                }
                Text(c.latest.snippet).font(.system(size: 12)).lineLimit(3, reservesSpace: true)
            }
        }
        .font(.system(size: 11)).foregroundStyle(isStrong ? Color.white.opacity(0.8) : .secondary)
        .padding(.leading, 12).padding(.trailing, 14).padding(.vertical, 5)
    }

    // Quiet by design: the list should look like any other inbox.
    @ViewBuilder private var expiryHint: some View {
        if let until = conversation.snoozedUntil {
            hint(Dates.day(until), "clock").help("Snoozed until \(Dates.full(until))")
        } else if let due = conversation.due {
            hint(Dates.day(due), "calendar").help("Due \(Dates.day(due))")
        } else if let at = conversation.expiresAt {
            hint(Dates.remaining(until: at), "hourglass").help("Expires \(Dates.full(at))")
        }
    }

    private func hint(_ text: String, _ icon: String) -> some View {
        HStack(spacing: 2) { Image(systemName: icon).font(.system(size: 9)); Text(text) }.fixedSize()
    }

    private var who: String {
        let c = conversation
        if model.place?.view == .sent || model.place?.view == .drafts {
            let to = c.latest.to.map(\.display).joined(separator: ", ")
            return to.isEmpty ? "(No Recipient)" : "To: \(to)"
        }
        return c.participants(excluding: model.ownAddresses)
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
        if cs.contains(where: { $0.messages.contains(where: \.isInInbox) }) { Menu("Snooze") { SnoozeMenu(conversations: cs) } }
        LabelMenus(conversations: cs)
        if let sender = cs.first.map({ model.correspondent($0) }), cs.allSatisfy({ model.correspondent($0).email.lowercased() == sender.email.lowercased() }) {
            PictureMenu(sender: sender)
        }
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
    var anchor: String?

    var body: some View {
        Button("Expire After a Day") { model.setExpiry(conversations, .fleeting) }
        Button("Expire After a Date…") { model.ask(.expiry, conversations, from: anchor) }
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
    var anchor: String?

    var body: some View {
        Button("Today") { set(0) }
        Button("Tomorrow") { set(1) }
        Button("In a Week") { set(7) }
        Button("Other…") { model.ask(.due, conversations, from: anchor) }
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

struct SnoozeMenu: View {
    @Environment(AppModel.self) private var model
    let conversations: [Conversation]
    var anchor: String?

    var body: some View {
        ForEach(SnoozeTime.choices()) { t in
            Button("\(t.title), \(t.label)") { model.snooze(conversations, until: t.date) }
        }
        Button("Other…") { model.ask(.snooze, conversations, from: anchor) }
        if conversations.contains(where: { $0.snoozedUntil != nil }) {
            Divider()
            Button("Return to Inbox Now") { model.snooze(conversations, until: nil) }
        }
    }
}

private extension SnoozeTime {
    var label: String {
        let time = date.formatted(date: .omitted, time: .shortened)
        return Calendar.current.isDateInToday(date) || Calendar.current.isDateInTomorrow(date) ? time : "\(Dates.day(date)) \(time)"
    }
}

/// "Label" and "Move to", for one account at a time.
struct LabelMenus: View {
    @Environment(AppModel.self) private var model
    let conversations: [Conversation]
    var anchor: String?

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
                Button(model.isGmail(account) ? "New Label…" : "New Folder…") { model.ask(.newLabel, conversations, from: anchor) }
            }
        }
    }
}

/// Asks for a date or a name, in a popover. Clicking elsewhere or Escape closes it.
struct PromptView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let prompt: Prompt
    @State private var date = Calendar.current.startOfDay(for: .now).addingTimeInterval(86_400)
    /// Starts close to its real width, so the popover doesn't change size as it opens.
    @State private var calendarWidth: CGFloat
    @State private var name = ""
    @FocusState private var isNaming: Bool

    init(prompt: Prompt) {
        self.prompt = prompt
        _calendarWidth = State(initialValue: prompt.kind == .snooze ? 276 : 139)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            if prompt.kind == .newLabel {
                TextField("Name", text: $name).frame(width: 220).focused($isNaming)
            } else {
                DatePicker("", selection: $date, in: (prompt.kind == .snooze ? .now : Calendar.current.startOfDay(for: .now))...,
                           displayedComponents: prompt.kind == .snooze ? [.date, .hourAndMinute] : .date)
                    .datePickerStyle(.graphical).labelsHidden()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { calendarWidth = $0 }
                // As wide as the calendar, not the other way around.
                Text(note).font(.caption).foregroundStyle(.secondary)
                    .frame(width: calendarWidth, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button(prompt.kind == .newLabel ? "Create" : "Set") { set(); dismiss() }.keyboardShortcut(.defaultAction)
                    .disabled(prompt.kind == .newLabel && trimmed.isEmpty)
            }
        }
        .padding(14)
        .fixedSize()
        .onAppear {
            isNaming = prompt.kind == .newLabel
            // Midnight is no time to be reminded of anything.
            if prompt.kind == .snooze { date = Calendar.current.date(bySettingHour: SnoozeTime.morning, minute: 0, second: 0, of: date) ?? date }
        }
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func set() {
        let cs = prompt.conversations
        switch prompt.kind {
        case .due: model.setDue(cs, date)
        case .expiry: model.setExpiry(cs, .dated, until: date)
        case .snooze: model.snooze(cs, until: date)
        case .newLabel:
            guard let account = cs.first?.accountID else { return }
            let name = trimmed
            Task { await model.createLabel(name, accountID: account, then: cs) }
        }
    }

    private var title: String {
        switch prompt.kind {
        case .due: "Due Date"
        case .expiry: "Expire After"
        case .snooze: "Snooze Until"
        case .newLabel: prompt.conversations.first.map { model.isGmail($0.accountID) } == true ? "New Label" : "New Folder"
        }
    }

    private var note: String {
        switch prompt.kind {
        case .due: "Messages with a due date never expire."
        case .expiry: "Archived at the end of the day after this date."
        case .snooze: "Hidden from the Inbox until then."
        case .newLabel: ""
        }
    }
}
