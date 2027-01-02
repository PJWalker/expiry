import MailCore
import SwiftUI
import UniformTypeIdentifiers

struct DetailView: View {
    @Environment(AppModel.self) private var model
    @State private var width: CGFloat = 0

    var body: some View {
        let cs = model.selected, group = model.selectedGroup, isReading = group != nil || cs.count == 1
        VStack(spacing: 0) {
            if model.finder.isShown, isReading { FindBar(finder: model.finder).zIndex(2) }
            Group {
                if let group {
                    GroupView(group: group).id(group.id)
                } else if cs.isEmpty {
                    Text("No message selected").font(.system(size: 13)).foregroundStyle(.tertiary)
                } else if cs.count == 1 {
                    ConversationView(conversation: cs[0]).id(cs[0].id)
                } else {
                    VStack(spacing: 10) {
                        Text("\(cs.count) conversations selected").font(.system(size: 13)).foregroundStyle(.secondary)
                        ActionBar(conversations: cs, anchor: "selection", width: width - 32).fixedSize(horizontal: !model.actions.isCustomizing, vertical: true)
                    }.padding(.horizontal, 16)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        // The toolbar has nothing in it over this column, so messages reach the window's edge, and stay sharp there.
        .scrollEdgeEffectHidden(true, for: .top)
        .ignoresSafeArea(edges: .top)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .overlay(alignment: .bottom) { if model.actions.isCustomizing { ActionPalette(hasOwnBar: cs.isEmpty) } }
    }
}

/// Above the sidebar and the message list only. Hiding the shared background is what removes the glass capsules.
struct MailToolbar: ToolbarContent {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some ToolbarContent {
        item {
            button("New Message", "square.and.pencil") { if let d = model.newDraft() { openWindow(id: "compose", value: model.open(d)) } }
                .disabled(model.accounts.isEmpty)
        }
        item { SpaceToList().environment(model) }
        item {
            ListAligned {
                HStack(spacing: 2) {
                    SearchField()
                    FlatMenu(title: "Group and Sort", icon: "line.3.horizontal.decrease") { ArrangeMenu(model: model) }
                }
            }.environment(model)
        }
    }

    private func item(@ViewBuilder _ content: () -> some View) -> some ToolbarContent {
        ToolbarItem(placement: .navigation, content: content).sharedBackgroundVisibility(.hidden)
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
        let gap = max(0, list.minX + 8 - start)
        content.frame(width: max(120, list.maxX - 8 - start - gap)).padding(.leading, gap).padding(.trailing, 8)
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
        Color.clear.frame(width: width, height: 24).accessibilityHidden(true)
            .background(alignment: .leading) { WindowPosition { x = $0 }.frame(width: 1) }
            .background { NothingToBlur() }
    }
}

/// Reports where it is in the window. A toolbar item isn't told when the items before it change.
private struct WindowPosition: NSViewRepresentable {
    let changed: (CGFloat) -> Void

    final class Probe: NSView {
        var changed: (CGFloat) -> Void = { _ in }
        private var last: CGFloat?
        private var observers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { return }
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
            let x = convert(bounds, to: nil).minX
            if let last, abs(last - x) < 0.5 { return }
            last = x
            DispatchQueue.main.async { [changed] in changed(x) }   // not in the middle of a layout
        }
    }

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ v: Probe, context: Context) { v.changed = changed }
}

struct ConversationView: View {
    @Environment(AppModel.self) private var model
    let conversation: Conversation
    @State private var opened: Set<String> = []
    @State private var active = ActiveMessage()

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if showsSummary { SummaryView(conversation: conversation).padding(.horizontal, 16).padding(.vertical, 10) }
                    ForEach(conversation.messages) { m in
                        if m.id != conversation.messages.first?.id || showsSummary { HLine() }
                        MessageCard(message: m, isOpen: isOpen(m), active: active, isFirst: m.id == conversation.messages.first?.id) {
                            if opened.contains(m.id) { opened.remove(m.id) } else { opened.insert(m.id) }
                        } scrollToTop: { scroll.scrollTo(m.id, anchor: .top) }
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

    private var showsSummary: Bool { conversation.messages.count > 1 && (Summarizer.isAvailable || model.summary(of: conversation) != nil) }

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
    @State private var active = ActiveMessage()

    var body: some View {
        let conversations = self.conversations, first = conversations.first?.messages.first?.id
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(conversations.prefix(limit)) { c in
                        if c.messages.first?.id != first { HLine() }
                        ForEach(c.messages) { m in
                            MessageCard(message: m, isOpen: !closed.contains(m.id), active: active, isFirst: m.id == first, loads: seen.contains(m.id) || model.finder.isSearching, offersUnsubscribe: firsts.contains(m.id)) {
                                if closed.remove(m.id) == nil { closed.insert(m.id) }
                            } scrollToTop: { scroll.scrollTo(m.id, anchor: .top) }
                            .id(m.id)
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
    let active: ActiveMessage
    let isFirst: Bool
    var loads = true
    var offersUnsubscribe = true
    let toggle: () -> Void
    /// Brings its top to the top.
    let scrollToTop: () -> Void

    @State private var content: MIMEPart.Content?
    @State private var problem: String?
    @State private var height: CGFloat = 80
    @State private var blockedRemote = false
    @State private var invitation: Invitation?
    @State private var unsubscribe: [Unsubscribe] = []
    @State private var cardHeight: CGFloat = 0
    @State private var width: CGFloat = 0
    @State private var isStuck = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // While its message scrolls by, the header stays at the top, until the message's end pushes it out.
            // Not a pinned one of a lazy stack, which gets the heights of messages wrong.
            header
                .padding(.horizontal, 16).padding(.vertical, 8)
                .background(Style.content)
                .overlay(alignment: .bottom) { if isStuck { HLine() } }
                .visualEffect { [cardHeight] header, g in
                    header.offset(y: min(max(0, -g.frame(in: .scrollView).minY), max(0, cardHeight - g.size.height)))
                }
                .onGeometryChange(for: Bool.self) { $0.frame(in: .scrollView).minY < -0.5 } action: { isStuck = $0 }
                .zIndex(1)
            if isOpen { opened.padding(.horizontal, 16).padding(.bottom, 8) }
        }
        .font(.system(size: 12))
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { cardHeight = $0.height; width = $0.width }
        .onGeometryChange(for: Bool.self) { g in
            let f = g.frame(in: .scrollView)
            return f.minY < 1 && f.maxY > -1
        } action: { active.set(top: message.id, $0) }
        .background { PointerArea { active.set(hovered: message.id, $0) }.padding(.top, -1) }   // with the line above it
        .onDisappear { active.remove(message.id) }
        .contextMenu {
            Button("Reply") { open(model.reply(to: message, all: false)) }
            Button("Reply All") { open(model.reply(to: message, all: true)) }
            Button("Forward") { Task { open(await model.forward(message)) } }
            Divider()
            Button("Print…") { Task { await model.printMessages([message]) } }
            Divider()
            Button("Customize Message Actions…") { model.actions.isCustomizing = true }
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

    private var opened: some View {
        VStack(alignment: .leading, spacing: 8) {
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

    private func open(_ d: ComposeDraft?) { if let d { openWindow(id: "compose", value: model.open(d)) } }

    private var loadsRemote: Bool { model.allowsImages.contains(message.id) }

    /// Without the event, if it's shown above and was never a file.
    private var attachments: [MIMEPart] {
        (content?.attachments ?? []).filter { invitation == nil || !Invitation.isCalendar($0) || $0.filename != nil }
    }

    /// Only this message, for what the actions do.
    private var only: Conversation { Conversation(id: message.id, accountID: message.accountID, messages: [message], matching: [message]) }

    private var isAtTop: Bool { active.isAtTop(message.id, isFirst: isFirst) }

    private var showsActions: Bool {
        if model.actions.isCustomizing { return isAtTop }
        // Not taken away while they have a popover open.
        if let row = model.prompt?.row, row.hasPrefix("header:") { return row == anchor }
        return active.hovered.map { $0 == message.id } ?? isAtTop
    }

    private var anchor: String { "header:" + message.id }

    @ViewBuilder private var header: some View {
        let isDraft = message.labels.contains(Label.drafts)
        // The subject keeps some room. Actions that don't fit beside it go into the menu at their end.
        let room = min(ActionBar.width(of: model.actions.items), max(60, width - 32 - 40 - 130 - (isDraft ? 90 : 0)))
        let hasBar = showsActions && !model.actions.isCustomizing
        VStack(alignment: .leading, spacing: 4) {
            Button {
                // Without the text it stood over, a header that is stuck would be far above what's on screen.
                if isStuck, isOpen { scrollToTop() }
                toggle()
            } label: { summary(beside: (hasBar ? ActionBar.width(of: model.actions.items, in: room) + 8 : 0) + (isDraft ? 90 : 0)).contentShape(.rect) }
            .buttonStyle(.plain)
            .overlay(alignment: .topTrailing) {
                HStack(spacing: 8) {
                    if isDraft { Button("Edit Draft") { Task { open(await model.edit(draft: message)) } }.fixedSize() }
                    if hasBar { bar(room).fixedSize() }
                }
                .frame(height: Self.titleHeight)
            }
            if showsActions, model.actions.isCustomizing { bar(width - 72).padding(.leading, 40) }
        }
    }

    private func bar(_ width: CGFloat) -> some View {
        ActionBar(conversations: [only], message: message, anchor: anchor, width: width)
    }

    /// As high as the actions, so that nothing moves when they come and go.
    private static let titleHeight: CGFloat = 24

    /// The subject, with room for what is beside it, and the details below at full width.
    private func summary(beside: CGFloat) -> some View {
        let subject = message.subject.isEmpty ? "(No Subject)" : message.subject
        let people = message.to + message.cc
        return HStack(alignment: .top, spacing: 8) {
            AvatarView(sender: message.from).padding(.top, 2)
            VStack(alignment: .leading, spacing: 1) {
                Text(subject).font(.system(size: 14, weight: .semibold)).lineLimit(1).help(subject).accessibilityAddTraits(.isHeader)
                    .frame(maxWidth: .infinity, minHeight: Self.titleHeight, maxHeight: Self.titleHeight, alignment: .leading)
                    .padding(.trailing, beside)
                HStack(spacing: 8) {
                    if message.flagged { Image(systemName: "flag.fill").foregroundStyle(.orange).imageScale(.small).accessibilityLabel("Flagged") }
                    Text(width >= 420 ? message.received.formatted(date: .abbreviated, time: .shortened) : Dates.list(message.received)).foregroundStyle(.secondary).fixedSize()
                        .help(message.received.formatted(date: .complete, time: .shortened))
                    // The address only if all of it fits.
                    ViewThatFits(in: .horizontal) {
                        if !message.from.name.isEmpty { HStack(spacing: 8) { name; Text(message.from.email).foregroundStyle(.secondary).lineLimit(1) } }
                        name
                    }
                    .help(message.from.full)
                }
                if isOpen {
                    Text("To: " + people.map(\.display).joined(separator: ", ")).foregroundStyle(.secondary).lineLimit(1)
                        .help(people.map(\.full).joined(separator: ", "))
                } else {
                    Text(message.snippet).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var name: some View { Text(message.from.display).fontWeight(.medium).lineLimit(1) }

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
        let reason = message.expiry?.reason.flatMap { $0.isEmpty ? nil : " · \($0)" } ?? ""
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
