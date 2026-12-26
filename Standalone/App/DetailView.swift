import MailCore
import SwiftUI
import UniformTypeIdentifiers

struct DetailView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let group = model.selectedGroup
        switch model.selected.count {
        case _ where group != nil: GroupView(group: group!).id(group!.id)
        case 0: Text("No message selected").font(.system(size: 13)).foregroundStyle(.tertiary)
        case 1: ConversationView(conversation: model.selected[0]).id(model.selected[0].id)
        default: Text("\(model.selected.count) conversations selected").font(.system(size: 13)).foregroundStyle(.secondary)
        }
    }
}

/// One slim row of plain icons. Hiding the shared background is what removes the glass capsules.
struct MailToolbar: ToolbarContent {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    private func open(_ d: ComposeDraft?) { if let d { openWindow(id: "compose", value: model.open(d)) } }

    var body: some ToolbarContent {
        let none = model.selected.isEmpty, one = model.selected.count == 1
        ToolbarItem(placement: .navigation) {
            HStack(spacing: 1) {
                button(model.showsSidebar ? "Hide sidebar" : "Show sidebar", "sidebar.left") { model.showsSidebar.toggle() }
                button("Get all new mail", "arrow.clockwise") { Task { await model.refresh(full: true) } }.disabled(!model.syncing.isEmpty)
                button("New message", "square.and.pencil") { open(model.newDraft()) }.disabled(model.accounts.isEmpty)
            }
        }
        .sharedBackgroundVisibility(.hidden)
        ToolbarItem(placement: .principal) { SearchField().environment(model) }
            .sharedBackgroundVisibility(.hidden)
        ToolbarItem(placement: .primaryAction) {
            HStack(spacing: 8) {
                FlatMenu(title: "Group and sort", icon: "line.3.horizontal.decrease") { ArrangeMenu(model: model) }
                HStack(spacing: 1) {
                    button("Archive", "archivebox") { model.archive() }.disabled(none || !model.selectionIsInInbox)
                    button("Delete", "trash") { model.trash() }.disabled(none)
                    button(model.selectionIsJunk ? "Not junk" : "Move to Junk", "xmark.bin") { model.junk() }.disabled(none)
                }
                HStack(spacing: 1) {
                    button("Reply", "arrowshape.turn.up.left") { open(model.reply(all: false)) }.disabled(!one)
                    button("Reply all", "arrowshape.turn.up.left.2") { open(model.reply(all: true)) }.disabled(!one)
                    button("Forward", "arrowshape.turn.up.right") { Task { open(await model.forward()) } }.disabled(!one)
                }
                HStack(spacing: 1) {
                    button(model.selectionIsFlagged ? "Unflag" : "Flag", model.selectionIsFlagged ? "flag.fill" : "flag") { model.toggleFlag() }.disabled(none)
                    FlatMenu(title: "Due date", icon: "calendar") { DueMenu(conversations: model.selected).environment(model) }.disabled(none)
                    FlatMenu(title: "Expiry", icon: "hourglass") { ExpiryMenu(conversations: model.selected).environment(model) }.disabled(none)
                    FlatMenu(title: "Label or move", icon: "tag") { LabelMenus(conversations: model.selected).environment(model) }.disabled(none)
                }
            }
        }
        .sharedBackgroundVisibility(.hidden)
    }

    private func button(_ title: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { SwiftUI.Label(title, systemImage: icon) }.buttonStyle(FlatButtonStyle()).help(title)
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

    private func isOpen(_ m: MessageRecord) -> Bool { opened.contains(m.id) || conversation.messages.count == 1 }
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
                        MessageCard(message: m, isOpen: !closed.contains(m.id), loads: seen.contains(m.id)) {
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
    let toggle: () -> Void

    @State private var content: MIMEPart.Content?
    @State private var problem: String?
    @State private var height: CGFloat = 80
    @State private var loadsRemote = false
    @State private var blockedRemote = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: toggle) { header.contentShape(.rect) }.buttonStyle(.plain)
            if isOpen {
                ExpiryLine(message: message)
                if blockedRemote, !loadsRemote {
                    HStack {
                        Text("Remote images are blocked, so the sender can't tell you opened this.").foregroundStyle(.secondary)
                        Button("Load Images") { loadsRemote = true }.buttonStyle(.link)
                    }.font(.system(size: 11))
                }
                bodyView
                if let a = content?.attachments, !a.isEmpty { attachments(a) }
            }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 16).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contextMenu {
            Button("Reply") { open(model.reply(to: message, all: false)) }
            Button("Reply All") { open(model.reply(to: message, all: true)) }
            Button("Forward") { Task { open(await model.forward(message)) } }
        }
        .task(id: isOpen && loads) {
            guard isOpen, loads, content == nil else { return }
            do { content = try await model.content(of: message) } catch { problem = error.localizedDescription }
        }
    }

    private func open(_ d: ComposeDraft?) { if let d { openWindow(id: "compose", value: model.open(d)) } }

    private var header: some View {
        HStack(alignment: .top, spacing: 8) {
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
            MessageWebView(html: MessageHTML.page(content, loadsRemote: loadsRemote), height: $height)
                .frame(height: height)
                .onAppear { blockedRemote = MessageHTML.hasRemoteContent(content) }
        } else if let problem {
            Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
        } else {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity)
        }
    }

    private func attachments(_ list: [MIMEPart]) -> some View {
        FlowRow {
            ForEach(Array(list.enumerated()), id: \.offset) { _, part in
                Button { save(part) } label: {
                    Label("\(part.filename ?? "Attachment") (\(part.decoded.count.formatted(.byteCount(style: .file))))", systemImage: "paperclip")
                        .lineLimit(1)
                }.help("Save…")
            }
        }
    }

    private func save(_ part: MIMEPart) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = part.filename ?? "Attachment"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try part.decoded.write(to: url, options: .atomic)
            // Mark it as downloaded, so macOS checks it before opening.
            var values = URLResourceValues()
            values.quarantineProperties = [kLSQuarantineTypeKey as String: kLSQuarantineTypeEmailAttachment]
            var target = url
            try? target.setResourceValues(values)
        } catch { model.alert = error.localizedDescription }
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
                Image(systemName: message.due != nil ? "calendar" : "hourglass")
                Text(text)
                if message.expiresAt != nil {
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
        if let due = message.due { return "Due \(Dates.day(due))" }
        if !message.isInInbox { return message.expiredAt.map { "Expired \(Dates.full($0))\(reason)" } }
        if let at = message.expiresAt { return "Expires \(Dates.full(at))\(reason)" }
        if message.flagged { return nil }
        if message.expiry?.category == .needsAttention, message.expiry?.source != .user { return "Won't expire\(reason)" }
        return nil
    }
}
