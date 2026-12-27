import MailCore
import SwiftUI
import UniformTypeIdentifiers

struct DetailView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        content.safeAreaInset(edge: .top, spacing: 0) {
            if model.finder.isShown, !model.selected.isEmpty, model.selectedGroup != nil || model.selected.count == 1 { FindBar(finder: model.finder) }
        }
    }

    @ViewBuilder private var content: some View {
        let group = model.selectedGroup
        switch model.selected.count {
        case _ where group != nil: GroupView(group: group!).id(group!.id)
        case 0: Text("No message selected").font(.system(size: 13)).foregroundStyle(.tertiary)
        case 1: ConversationView(conversation: model.selected[0]).id(model.selected[0].id)
        default: Text("\(model.selected.count) conversations selected").font(.system(size: 13)).foregroundStyle(.secondary)
        }
    }
}

/// One slim row of plain icons, which the user can rearrange. Hiding the shared background is what removes the glass capsules.
struct MailToolbar: CustomizableToolbarContent {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    private func open(_ d: ComposeDraft?) { if let d { openWindow(id: "compose", value: model.open(d)) } }

    var body: some CustomizableToolbarContent {
        let none = model.selected.isEmpty, one = model.selected.count == 1
        Group {
            item("refresh", .navigation) {
                button("Get New Mail", "arrow.clockwise") { Task { await model.refresh(full: true) } }.disabled(!model.syncing.isEmpty)
            }
            item("compose", .navigation) {
                button("New Message", "square.and.pencil") { open(model.newDraft()) }.disabled(model.accounts.isEmpty)
            }
            // Not a ToolbarSpacer: it would share the free room equally with the one after the search field, and end anywhere.
            item("listSpace", .navigation) { SpaceToList().environment(model) }
            // It can be moved but not removed, or the search command would have nowhere to go.
            item("search", .navigation) { ListAligned { SearchField() }.environment(model) }
                .customizationBehavior(.reorderable)
        }
        // One of each spacer here also puts them in the customisation sheet, where they can be added any number of times.
        ToolbarSpacer(.flexible, placement: .primaryAction)
        Group {
            item("arrange") { FlatMenu(title: "Group and Sort", icon: "line.3.horizontal.decrease") { ArrangeMenu(model: model) } }
            item("archive") { button("Archive", "archivebox") { model.archive() }.disabled(none || !model.selectionIsInInbox) }
            item("delete") { button("Delete", "trash") { model.trash() }.disabled(none) }
            item("junk") { button(model.selectionIsJunk ? "Not Junk" : "Move to Junk", "xmark.bin") { model.junk() }.disabled(none) }
        }
        ToolbarSpacer(.fixed, placement: .primaryAction)
        Group {
            item("reply") { button("Reply", "arrowshape.turn.up.left") { open(model.reply(all: false)) }.disabled(!one) }
            item("replyAll") { button("Reply All", "arrowshape.turn.up.left.2") { open(model.reply(all: true)) }.disabled(!one) }
            item("forward") { button("Forward", "arrowshape.turn.up.right") { Task { open(await model.forward()) } }.disabled(!one) }
        }
        ToolbarSpacer(.fixed, placement: .primaryAction)
        Group {
            item("flag") {
                button(model.selectionIsFlagged ? "Unflag" : "Flag", model.selectionIsFlagged ? "flag.fill" : "flag") { model.toggleFlag() }.disabled(none)
            }
            item("due") { FlatMenu(title: "Due Date", icon: "calendar") { DueMenu(conversations: model.selected).environment(model) }.disabled(none) }
            item("snooze") { FlatMenu(title: "Snooze", icon: "clock") { SnoozeMenu(conversations: model.selected).environment(model) }.disabled(none || !model.selectionIsInInbox) }
            item("expiry") { FlatMenu(title: "Expiry", icon: "hourglass") { ExpiryMenu(conversations: model.selected).environment(model) }.disabled(none) }
            item("label") { FlatMenu(title: "Label or Move", icon: "tag") { LabelMenus(conversations: model.selected).environment(model) }.disabled(none) }
        }
        Group {
            // Only in the customisation sheet at first.
            item("read", shows: false) {
                button(model.selectionIsUnread ? "Mark as Read" : "Mark as Unread", model.selectionIsUnread ? "envelope.open" : "envelope.badge") { model.toggleRead() }.disabled(none)
            }
            item("inbox", shows: false) {
                button("Move to Inbox", "tray.and.arrow.down") { model.moveToInbox() }.disabled(none || model.selectionIsInInbox)
            }
            item("print", shows: false) { button("Print", "printer") { Task { await model.printMessages() } }.disabled(none) }
            // macOS has no separators for toolbars any more. Other items than spaces can only be added once, so there are a few.
            separator(1)
            separator(2)
            separator(3)
            separator(4)
        }
    }

    private func separator(_ n: Int) -> some CustomizableToolbarContent {
        item("separator\(n)", shows: false) {
            // The label is what the customisation sheet calls it.
            SwiftUI.Label { Text("Separator") } icon: { Style.line.frame(width: 1, height: 16) }
                .labelStyle(.iconOnly).frame(width: 9, height: 24).accessibilityHidden(true)
        }
    }

    private func item(_ id: String, _ placement: ToolbarItemPlacement = .primaryAction, shows: Bool = true,
                      @ViewBuilder _ content: () -> some View) -> some CustomizableToolbarContent {
        ToolbarItem(id: id, placement: placement, showsByDefault: shows) {
            // Mail is blurred only behind what can be seen.
            content().background { if id != "listSpace" { WindowSpan(items: model.toolbarItems) } }
        }
        .sharedBackgroundVisibility(.hidden)
    }

    private func button(_ title: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { SwiftUI.Label(title, systemImage: icon) }.buttonStyle(FlatButtonStyle()).help(title)
    }
}

/// Gives its content the left and right edges of the message list, as far as the items before it leave room.
private struct ListAligned<Content: View>: View {
    @Environment(AppModel.self) private var model
    @ViewBuilder let content: Content
    /// Where the toolbar put this item, in the window.
    @State private var x: CGFloat?

    var body: some View {
        let list = model.listColumn
        let start = x ?? list.minX
        // Moved to the right of the list, it can't line up any more, so it just keeps a useful width.
        let gap = start < list.maxX - 120 ? max(0, list.minX + 8 - start) : 0
        let width = start < list.maxX - 120 ? list.maxX - 8 - start - gap : 200
        content.frame(width: max(120, width)).padding(.leading, gap).padding(.trailing, 8)
            .background(alignment: .leading) { WindowPosition { x = $0 }.frame(width: 1) }
    }
}

/// Stretches from the buttons above the sidebar to the message list.
private struct SpaceToList: View {
    @Environment(AppModel.self) private var model
    @State private var x: CGFloat?

    var body: some View {
        // The toolbar puts some room between items too. `ListAligned` makes up what's left.
        let width = x.map { max(1, model.listColumn.minX - 8 - $0) } ?? 24
        // The label is what the customisation sheet calls it.
        SwiftUI.Label { Text("Space to Message List") } icon: { Color.clear.frame(width: width, height: 24) }
            .labelStyle(.iconOnly).accessibilityHidden(true)
            .background(alignment: .leading) { WindowPosition { x = $0 }.frame(width: 1) }
    }
}

/// Reports where it is in the window. A toolbar item isn't told when the items before it change.
private struct WindowPosition: NSViewRepresentable {
    let changed: (CGFloat) -> Void

    final class Probe: NSView {
        /// Nil once it has left the toolbar.
        var changed: (ClosedRange<CGFloat>?) -> Void = { _ in }
        private var last: ClosedRange<CGFloat>?
        private var observers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { return report(nil) }
            // Moving the toolbar item moves a view around this one. A window update only follows an event.
            var watched: [(Notification.Name, AnyObject)] = [(NSWindow.didUpdateNotification, window)]
            var parent = superview
            while let p = parent { p.postsFrameChangedNotifications = true; watched.append((NSView.frameDidChangeNotification, p)); parent = p.superview }
            observers = watched.map { name, object in
                NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.measure() }
                }
            }
            measure()
        }

        private func measure() {
            // To draw the customisation sheet, macOS puts copies of the items into hidden windows of its own. They share
            // this item's state, so where they are must not count. In full screen the real toolbar has its own window too.
            guard let window, window.toolbar != nil || window.className.contains("FullScreen") else { return }
            // An item that doesn't fit any more goes into the toolbar's overflow menu.
            guard !isHiddenOrHasHiddenAncestor else { return report(nil) }
            let r = convert(bounds, to: nil)
            if let last, abs(last.lowerBound - r.minX) < 0.5, abs(last.upperBound - r.maxX) < 0.5 { return }
            report(r.minX...r.maxX)
        }

        private func report(_ range: ClosedRange<CGFloat>?) {
            guard range != last else { return }
            last = range
            DispatchQueue.main.async { [changed] in changed(range) }   // not in the middle of a layout
        }
    }

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ v: Probe, context: Context) { v.changed = { [changed] in if let r = $0 { changed(r.lowerBound) } } }
}

/// Notes how much of the toolbar the item in front of it takes.
private struct WindowSpan: NSViewRepresentable {
    let items: ToolbarItems

    func makeNSView(context: Context) -> WindowPosition.Probe { WindowPosition.Probe() }
    func updateNSView(_ v: WindowPosition.Probe, context: Context) {
        let id = ObjectIdentifier(v)
        v.changed = { [items] in items.frames[id] = $0 }
    }
}

struct ConversationView: View {
    @Environment(AppModel.self) private var model
    let conversation: Conversation
    @State private var opened: Set<String> = []

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text(conversation.subject).font(.system(size: 15, weight: .semibold)).textSelection(.enabled)
                        .padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 10)
                    if conversation.messages.count > 1 { SummaryView(conversation: conversation).padding(.horizontal, 16).padding(.bottom, 10) }
                    ForEach(conversation.messages) { m in
                        HLine()
                        MessageCard(message: m, isOpen: isOpen(m)) {
                            if opened.contains(m.id) { opened.remove(m.id) } else { opened.insert(m.id) }
                        }
                        .id(m.id)
                    }
                }
                .padding(.bottom, 12)
            }
            .onAppear {
                // As in Gmail, only the newest message starts out open.
                opened = [conversation.latest.id]
                if conversation.messages.count > 1 { scroll.scrollTo(conversation.latest.id, anchor: .top) }
            }
        }
    }

    /// Finding opens them all, or it would miss what's in the closed ones.
    private func isOpen(_ m: MessageRecord) -> Bool { opened.contains(m.id) || conversation.messages.count == 1 || model.finder.isSearching }
}

/// All the mail of a selected group, opened, in the order of the list.
struct GroupView: View {
    @Environment(AppModel.self) private var model
    let group: ConversationGroup
    @State private var closed: Set<String> = []
    /// The order when it was selected. Reading mail can re-sort the list, but shouldn't move what's being read.
    @State private var order: [String: Int] = [:]
    /// Messages load when they first come on screen, and then stay. A lazy stack would drop them again
    /// and get their heights wrong, so mail would jump when scrolling back up.
    @State private var seen: Set<String> = []
    @State private var limit = 30

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(group.title).font(.system(size: 15, weight: .semibold)).textSelection(.enabled)
                    Text("\(group.conversations.count) conversations").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 10)
                ForEach(conversations.prefix(limit)) { c in
                    HLine()
                    Text(c.subject).font(.system(size: 13, weight: .semibold)).textSelection(.enabled)
                        .padding(.horizontal, 16).padding(.top, 10)
                    ForEach(c.messages) { m in
                        MessageCard(message: m, isOpen: !closed.contains(m.id), loads: seen.contains(m.id) || model.finder.isSearching, offersUnsubscribe: firsts.contains(m.id)) {
                            if closed.remove(m.id) == nil { closed.insert(m.id) }
                        }
                        .modifier(ReadWhenSeen(isUnread: !m.seen, appeared: { seen.insert(m.id) }) { model.markRead(m) })
                    }
                }
                if limit < group.conversations.count {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding()
                        .onScrollVisibilityChange(threshold: 0.01) { if $0 { limit += 30 } }
                }
            }
            .padding(.bottom, 12)
        }
        .onAppear { order = Dictionary(group.conversations.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a }) }
    }

    /// The first message of each sender. Offering to unsubscribe on every one of a newsletter's issues would be noise.
    private var firsts: Set<String> {
        var senders = Set<String>()
        return Set(conversations.flatMap(\.messages).filter { senders.insert($0.from.email.lowercased()).inserted }.map(\.id))
    }

    /// Mail that has arrived since comes first.
    private var conversations: [Conversation] {
        group.conversations.enumerated().sorted { (order[$0.element.id] ?? -1, $0.offset) < (order[$1.element.id] ?? -1, $1.offset) }.map(\.element)
    }
}

/// Marks a message as read once it has been on screen for a second, so passing over a group leaves it unread.
private struct ReadWhenSeen: ViewModifier {
    let isUnread: Bool
    let appeared: () -> Void
    let read: () -> Void
    @State private var isVisible = false

    func body(content: Content) -> some View {
        content
            // Low, because a long message never has much of itself on screen.
            .onScrollVisibilityChange(threshold: 0.001) {
                isVisible = $0
                if $0 { appeared() }
            }
            .task(id: isVisible) {
                guard isVisible, isUnread else { return }
                try? await Task.sleep(for: .seconds(1))
                if !Task.isCancelled { read() }
            }
    }
}

struct MessageCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    let message: MessageRecord
    let isOpen: Bool
    var loads = true
    var offersUnsubscribe = true
    let toggle: () -> Void

    @State private var content: MIMEPart.Content?
    @State private var problem: String?
    @State private var height: CGFloat = 80
    @State private var blockedRemote = false
    @State private var invitation: Invitation?
    @State private var unsubscribe: [Unsubscribe] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: toggle) { header.contentShape(.rect) }.buttonStyle(.plain)
            if isOpen {
                ExpiryLine(message: message)
                if let invitation { InvitationView(invitation: invitation, message: message) }
                if offersUnsubscribe, !unsubscribe.isEmpty { UnsubscribeLine(message: message, ways: unsubscribe) }
                if blockedRemote, !loadsRemote {
                    HStack {
                        Text("Remote images are blocked, so the sender can't tell you opened this.").foregroundStyle(.secondary)
                        Button("Load Images") { model.allowsImages.insert(message.id) }.buttonStyle(.link)
                    }.font(.system(size: 11))
                }
                bodyView
                if !attachments.isEmpty { AttachmentsView(messageID: message.id, parts: attachments) }
            }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 16).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contextMenu {
            Button("Reply") { open(model.reply(to: message, all: false)) }
            Button("Reply All") { open(model.reply(to: message, all: true)) }
            Button("Forward") { Task { open(await model.forward(message)) } }
            Divider()
            Button("Print…") { Task { await model.printMessages([message]) } }
        }
        .task(id: isOpen && loads) {
            guard isOpen, loads, content == nil else { return }
            unsubscribe = await model.waysToUnsubscribe(from: message)
            do {
                let c = try await model.content(of: message)
                invitation = Invitation.find(in: c.attachments)
                content = c
            } catch { problem = error.localizedDescription }
        }
    }

    private func open(_ d: ComposeDraft?) { if let d { openWindow(id: "compose", value: model.open(d)) } }

    private var loadsRemote: Bool { model.allowsImages.contains(message.id) }

    /// Without the event, if it's shown above and was never a file.
    private var attachments: [MIMEPart] {
        (content?.attachments ?? []).filter { invitation == nil || !Invitation.isCalendar($0) || $0.filename != nil }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 8) {
            AvatarView(sender: message.from).padding(.top, 1)
            VStack(alignment: .leading, spacing: 1) {
                HStack {
                    Text(message.from.display).font(.system(size: 13, weight: .semibold)).lineLimit(1).layoutPriority(1)
                    if isOpen, !message.from.name.isEmpty { Text(message.from.email).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).textSelection(.enabled) }
                    Spacer()
                    if message.flagged { Image(systemName: "flag.fill").foregroundStyle(.orange).imageScale(.small) }
                    Text(isOpen ? message.received.formatted(date: .abbreviated, time: .shortened) : Dates.list(message.received)).foregroundStyle(.secondary).fixedSize()
                }
                if isOpen {
                    Text("To: " + (message.to + message.cc).map(\.display).joined(separator: ", ")).foregroundStyle(.secondary).lineLimit(2)
                } else {
                    Text(message.snippet).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            if message.labels.contains(Label.drafts) {
                Button("Edit Draft") { Task { open(await model.edit(draft: message)) } }
            }
        }
    }

    @ViewBuilder private var bodyView: some View {
        if let content {
            MessageWebView(html: MessageHTML.page(content, loadsRemote: loadsRemote), finder: model.finder, height: $height)
                .frame(height: height)
                .onAppear { blockedRemote = MessageHTML.hasRemoteContent(content) }
        } else if let problem {
            Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
        } else {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity)
        }
    }
}

/// Wraps attachments onto new lines when they don't fit.
struct FlowRow: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, width: proposal.width ?? .infinity).size
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (s, p) in zip(subviews, arrange(subviews, width: bounds.width).points) {
            s.place(at: CGPoint(x: bounds.minX + p.x, y: bounds.minY + p.y), proposal: ProposedViewSize(width: bounds.width, height: nil))
        }
    }
    private func arrange(_ subviews: Subviews, width: CGFloat) -> (size: CGSize, points: [CGPoint]) {
        var points: [CGPoint] = [], x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.init(width: width.isFinite ? width : nil, height: nil))
            if x > 0, x + size.width > width { x = 0; y += line + spacing; line = 0 }
            points.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            widest = max(widest, x - spacing)
            line = max(line, size.height)
        }
        return (CGSize(width: widest, height: y + line), points)
    }
}

/// One quiet line under the header: what will happen to this message, and why.
struct ExpiryLine: View {
    @Environment(AppModel.self) private var model
    let message: MessageRecord

    var body: some View {
        if let text {
            HStack(spacing: 6) {
                Image(systemName: message.snoozedUntil != nil ? "clock" : message.due != nil ? "calendar" : "hourglass")
                Text(text)
                if message.snoozedUntil != nil {
                    Button("Return to Inbox Now") { model.snooze([only], until: nil) }.buttonStyle(.link)
                } else if message.expiresAt != nil {
                    Button("Keep") { model.setExpiry([only], .needsAttention) }.buttonStyle(.link)
                } else if message.expiredAt != nil, !message.isInInbox {
                    Button("Move to Inbox") { model.moveToInbox([only]) }.buttonStyle(.link)
                }
            }
            .font(.system(size: 11)).foregroundStyle(.secondary)
            .help(message.expiry?.reason ?? "")
        }
    }

    private var only: Conversation { Conversation(id: message.id, accountID: message.accountID, messages: [message], matching: [message]) }

    private var text: String? {
        let reason = message.expiry?.reason.map { " · \($0)" } ?? ""
        if let until = message.snoozedUntil { return "Snoozed until \(Dates.full(until))" }
        if let due = message.due { return "Due \(Dates.day(due))" }
        if !message.isInInbox { return message.expiredAt.map { "Expired \(Dates.full($0))\(reason)" } }
        if let at = message.expiresAt { return "Expires \(Dates.full(at))\(reason)" }
        if message.flagged { return nil }
        if message.expiry?.category == .needsAttention, message.expiry?.source != .user { return "Won't expire\(reason)" }
        return nil
    }
}

/// Offers to leave a mailing list, more plainly once its mail keeps expiring.
struct UnsubscribeLine: View {
    @Environment(AppModel.self) private var model
    let message: MessageRecord
    let ways: [Unsubscribe]

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "newspaper")
            Text(text)
            if model.unsubscribing.contains(sender) {
                ProgressView().controlSize(.mini)
            } else if isOffered {
                Button(done == nil ? "Unsubscribe" : "Unsubscribe Again") { Task { await model.unsubscribe(from: message, ways) } }
                    .buttonStyle(.link).help(help)
            }
        }
        .font(.system(size: 11)).foregroundStyle(.secondary)
    }

    private var sender: String { message.from.email.lowercased() }
    private var done: Date? { _ = model.revision; return model.store.unsubscribed[sender] }
    /// Lists get ten days to stop, as US law allows them.
    private var isOffered: Bool { done.map { message.received > $0.addingTimeInterval(10 * 86_400) } ?? true }

    private var text: String {
        if let done { return "You unsubscribed on \(done.formatted(date: .abbreviated, time: .omitted))" }
        let expired = model.store.expiredCount(from: sender)
        return expired >= 3 ? "\(expired) messages from this sender have expired unhandled" : "Mailing list"
    }

    private var help: String {
        switch ways.first {
        case .request: "Asks the sender to take you off the list"
        case .mail(let to, _, _): "Sends an email to \(to)"
        case .page, nil: "Opens the sender's web page"
        }
    }
}
