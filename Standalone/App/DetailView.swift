import MailCore
import SwiftUI
import UniformTypeIdentifiers

struct DetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Group {
            switch model.selected.count {
            case 0: ContentUnavailableView("No Message Selected", systemImage: "envelope")
            case 1: ConversationView(conversation: model.selected[0]).id(model.selected[0].id)
            default: ContentUnavailableView("\(model.selected.count) Conversations Selected", systemImage: "envelope.badge")
            }
        }
        .toolbar { toolbar }
    }

    private func open(_ d: ComposeDraft?) { if let d { openWindow(id: "compose", value: model.open(d)) } }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        let none = model.selected.isEmpty
        ToolbarItem {
            Button { open(model.newDraft()) } label: { Label("New Message", systemImage: "square.and.pencil") }
                .help("New message").disabled(model.accounts.isEmpty)
        }
        ToolbarItemGroup {
            Button { model.archive() } label: { Label("Archive", systemImage: "archivebox") }
                .help("Archive").disabled(none || !model.selectionIsInInbox)
            Button { model.trash() } label: { Label("Delete", systemImage: "trash") }.help("Delete").disabled(none)
            Button { model.junk() } label: { Label(model.selectionIsJunk ? "Not Junk" : "Junk", systemImage: "xmark.bin") }
                .help(model.selectionIsJunk ? "Not junk" : "Move to Junk").disabled(none)
        }
        ToolbarItemGroup {
            Button { open(model.reply(all: false)) } label: { Label("Reply", systemImage: "arrowshape.turn.up.left") }.help("Reply")
                .disabled(model.selected.count != 1)
            Button { open(model.reply(all: true)) } label: { Label("Reply All", systemImage: "arrowshape.turn.up.left.2") }.help("Reply all")
                .disabled(model.selected.count != 1)
            Button { Task { open(await model.forward()) } } label: { Label("Forward", systemImage: "arrowshape.turn.up.right") }.help("Forward")
                .disabled(model.selected.count != 1)
        }
        ToolbarItemGroup {
            Button { model.toggleFlag() } label: { Label("Flag", systemImage: model.selectionIsFlagged ? "flag.fill" : "flag") }
                .help("Flag").disabled(none)
            Menu { DueMenu(conversations: model.selected) } label: { Label("Due Date", systemImage: "calendar") }
                .help("Set a due date").disabled(none)
            Menu { ExpiryMenu(conversations: model.selected) } label: { Label("Expiry", systemImage: "hourglass") }
                .help("Change when it expires").disabled(none)
            Menu { LabelMenus(conversations: model.selected) } label: { Label("Label", systemImage: "tag") }
                .help("Label or move").disabled(none)
        }
    }
}

struct ConversationView: View {
    @Environment(AppModel.self) private var model
    let conversation: Conversation
    @State private var opened: Set<String> = []

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text(conversation.subject).font(.title2).fontWeight(.semibold).textSelection(.enabled)
                    ForEach(conversation.messages) { m in
                        MessageCard(message: m, isOpen: isOpen(m)) {
                            if opened.contains(m.id) { opened.remove(m.id) } else { opened.insert(m.id) }
                        }
                        .id(m.id)
                    }
                }
                .padding(16)
            }
            .onAppear {
                // As in Gmail, only the newest message (and unread ones) start out open.
                opened = [conversation.latest.id]
                if conversation.messages.count > 1 { scroll.scrollTo(conversation.latest.id, anchor: .top) }
            }
        }
    }

    private func isOpen(_ m: MessageRecord) -> Bool { opened.contains(m.id) || conversation.messages.count == 1 }
}

struct MessageCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    let message: MessageRecord
    let isOpen: Bool
    let toggle: () -> Void

    @State private var content: MIMEPart.Content?
    @State private var problem: String?
    @State private var height: CGFloat = 80
    @State private var loadsRemote = false
    @State private var blockedRemote = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: toggle) { header.contentShape(.rect) }.buttonStyle(.plain)
            if isOpen {
                ExpiryLine(message: message)
                if blockedRemote, !loadsRemote {
                    HStack {
                        Text("Remote images are blocked, so the sender can't tell you opened this.").foregroundStyle(.secondary)
                        Button("Load Images") { loadsRemote = true }.buttonStyle(.link)
                    }.font(.caption)
                }
                bodyView
                if let a = content?.attachments, !a.isEmpty { attachments(a) }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: .rect(cornerRadius: 10))
        .contextMenu {
            Button("Reply") { open(model.reply(to: message, all: false)) }
            Button("Reply All") { open(model.reply(to: message, all: true)) }
            Button("Forward") { Task { open(await model.forward(message)) } }
        }
        .task(id: isOpen) {
            guard isOpen, content == nil else { return }
            do { content = try await model.content(of: message) } catch { problem = error.localizedDescription }
        }
    }

    private func open(_ d: ComposeDraft?) { if let d { openWindow(id: "compose", value: model.open(d)) } }

    private var header: some View {
        HStack(alignment: .top, spacing: 10) {
            Text(String(message.from.display.first(where: \.isLetter) ?? "?").uppercased())
                .font(.headline).foregroundStyle(.secondary)
                .frame(width: 34, height: 34).background(.quaternary, in: .circle).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                HStack {
                    Text(message.from.display).fontWeight(.semibold)
                    if isOpen, !message.from.name.isEmpty { Text(message.from.email).foregroundStyle(.secondary).textSelection(.enabled) }
                    Spacer()
                    if message.flagged { Image(systemName: "flag.fill").foregroundStyle(.orange).imageScale(.small) }
                    Text(isOpen ? message.received.formatted(date: .abbreviated, time: .shortened) : Dates.list(message.received)).foregroundStyle(.secondary)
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
            .font(.caption).foregroundStyle(.secondary)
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
