import MailCore
import SwiftUI

/// What the header of a message offers. The spaces and the separator can be used more than once.
enum MessageAction: String, CaseIterable {
    case reply, replyAll, forward, archive, delete, junk, flag, due, snooze, expiry, label, read, inbox, print, separator, space, flexibleSpace

    static let standard: [MessageAction] = [.archive, .delete, .junk, .space, .reply, .replyAll, .forward, .space, .flag, .due, .snooze, .expiry, .label]

    var repeats: Bool { self == .separator || self == .space || self == .flexibleSpace }
    var isMenu: Bool { self == .due || self == .snooze || self == .expiry || self == .label }
    var width: CGFloat { self == .separator ? 9 : self == .space || self == .flexibleSpace ? 14 : isMenu ? 38 : 28 }

    /// Whether its menu has the choice that asks this.
    func asks(_ kind: Prompt.Kind) -> Bool {
        switch kind {
        case .due: self == .due
        case .snooze: self == .snooze
        case .expiry: self == .expiry
        case .newLabel: self == .label
        default: false
        }
    }

    var title: String {
        switch self {
        case .reply: "Reply"
        case .replyAll: "Reply All"
        case .forward: "Forward"
        case .archive: "Archive"
        case .delete: "Delete"
        case .junk: "Junk"
        case .flag: "Flag"
        case .due: "Due Date"
        case .snooze: "Snooze"
        case .expiry: "Expiry"
        case .label: "Label or Move"
        case .read: "Read or Unread"
        case .inbox: "Move to Inbox"
        case .print: "Print"
        case .separator: "Separator"
        case .space: "Space"
        case .flexibleSpace: "Flexible Space"
        }
    }

    var icon: String {
        switch self {
        case .reply: "arrowshape.turn.up.left"
        case .replyAll: "arrowshape.turn.up.left.2"
        case .forward: "arrowshape.turn.up.right"
        case .archive: "archivebox"
        case .delete: "trash"
        case .junk: "xmark.bin"
        case .flag: "flag"
        case .due: "calendar"
        case .snooze: "clock"
        case .expiry: "hourglass"
        case .label: "tag"
        case .read: "envelope.open"
        case .inbox: "tray.and.arrow.down"
        case .print: "printer"
        case .separator, .space, .flexibleSpace: ""
        }
    }
}

/// The user's choice and order of them, for all messages.
@MainActor @Observable
final class MessageActions {
    struct Item: Identifiable, Equatable {
        let id = UUID()
        let action: MessageAction
    }

    private(set) var items: [Item] { didSet { UserDefaults.standard.set(items.map(\.action.rawValue), forKey: Self.key) } }
    var isCustomizing = false
    private static let key = "messageActions"

    init() {
        let saved = UserDefaults.standard.stringArray(forKey: Self.key)?.compactMap(MessageAction.init) ?? Self.fromToolbar()
        items = (saved ?? MessageAction.standard).map(Item.init)
    }

    /// These used to be in the window's toolbar. Someone who arranged that finds them here in the same order.
    private static func fromToolbar() -> [MessageAction]? {
        for (key, value) in UserDefaults.standard.dictionaryRepresentation() where key.hasPrefix("NSToolbar Configuration") {
            guard let ids = (value as? [String: Any])?["TB Item Identifiers"] as? [String], ids.contains("search") else { continue }
            var found = ids.compactMap { id -> MessageAction? in
                if id.hasPrefix("separator") { return .separator }
                if id == "NSToolbarSpaceItem" { return .space }
                if id == "NSToolbarFlexibleSpaceItem" { return .flexibleSpace }
                return MessageAction(rawValue: id)
            }
            // What stood around the search field has no meaning here.
            while found.first?.repeats == true { found.removeFirst() }
            while found.last?.repeats == true { found.removeLast() }
            return found.isEmpty ? nil : found
        }
        return nil
    }

    // MARK: Customizing

    /// What is being dragged, as text: an item that is there already, a new one, or the default set.
    static func drag(_ item: Item) -> String { "expiry-item:" + item.id.uuidString }
    static func drag(_ action: MessageAction) -> String { "expiry-action:" + action.rawValue }
    static let dragStandard = "expiry-standard"

    /// Puts it at a position, or at the end.
    @discardableResult
    func drop(_ dragged: String, at index: Int? = nil) -> Bool {
        if dragged == Self.dragStandard { items = MessageAction.standard.map(Item.init); return true }
        let moved: Item
        if let old = item(dragged) {
            moved = old
        } else if dragged.hasPrefix("expiry-action:"), let a = MessageAction(rawValue: String(dragged.dropFirst(14))) {
            moved = (a.repeats ? nil : items.first { $0.action == a }) ?? Item(action: a)
        } else { return false }
        var new = items, to = index ?? new.count
        if let from = new.firstIndex(of: moved) {
            new.remove(at: from)
            if from < to { to -= 1 }
        }
        new.insert(moved, at: min(max(to, 0), new.count))
        if new != items { items = new }
        return true
    }

    /// Dropped somewhere else, so it goes away, as in a toolbar.
    func dropOutside(_ dragged: String) -> Bool {
        guard let i = item(dragged) else { return false }
        remove(i)
        return true
    }

    func remove(_ item: Item) { items.removeAll { $0.id == item.id } }

    private func item(_ dragged: String) -> Item? { items.first { Self.drag($0) == dragged } }
}

/// The actions in the header of a message, or for several selected conversations.
struct ActionBar: View {
    @Environment(AppModel.self) private var model
    let conversations: [Conversation]
    /// The one to reply to.
    var message: MessageRecord?
    /// Tells its popover from the message list's.
    let anchor: String
    /// How much room there is. What doesn't fit goes into a menu at the end.
    let width: CGFloat

    static func width(of items: [MessageActions.Item]) -> CGFloat { items.reduce(0) { $0 + $1.action.width + 1 } }

    /// How much of the room they take, with the menu for those that don't fit.
    static func width(of items: [MessageActions.Item], in room: CGFloat) -> CGFloat {
        let all = width(of: items)
        return all <= room ? all : width(of: Array(items.prefix(fitting(items, room)))) + 29
    }

    var body: some View {
        Group {
            if model.actions.isCustomizing { EditableActions() } else { bar }
        }
        .modifier(PromptPopover(anchor: anchor) { kind in !shown.contains { $0.asks(kind) } })
    }

    /// The ones that aren't in the menu at the end.
    private var shown: [MessageAction] {
        let items = model.actions.items
        return model.actions.isCustomizing ? [] : items.prefix(Self.fitting(items, width)).map(\.action)
    }

    private var bar: some View {
        let items = model.actions.items, shown = Self.fitting(items, width), rest = items.dropFirst(shown).filter { !$0.action.repeats }
        return HStack(spacing: 1) {
            ForEach(items.prefix(shown)) { view($0.action) }
            if !rest.isEmpty {
                Menu { ForEach(Array(rest)) { view($0.action, inMenu: true) } } label: { SwiftUI.Label("More", systemImage: "chevron.right.2") }
                    .menuStyle(.button).menuIndicator(.hidden).buttonStyle(FlatButtonStyle()).fixedSize().help("More")
            }
        }
    }

    private static func fitting(_ items: [MessageActions.Item], _ width: CGFloat) -> Int {
        if Self.width(of: items) <= width { return items.count }
        var used: CGFloat = 29
        return items.prefix { used += $0.action.width + 1; return used <= width }.count
    }

    @ViewBuilder private func view(_ a: MessageAction, inMenu: Bool = false) -> some View {
        switch a {
        case .separator: Style.line.frame(width: 1, height: 16).frame(width: 9)
        case .space: Color.clear.frame(width: 14, height: 1)
        case .flexibleSpace: Spacer(minLength: 14)
        default: MessageActionButton(action: a, conversations: conversations, message: message, anchor: anchor, inMenu: inMenu)
        }
    }
}

private struct MessageActionButton: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    let action: MessageAction
    let conversations: [Conversation]
    let message: MessageRecord?
    let anchor: String
    let inMenu: Bool

    var body: some View {
        let cs = conversations, isInInbox = cs.contains { $0.messages.contains(where: \.isInInbox) }
        switch action {
        case .reply: button { open(model.reply(to: message, all: false)) }.disabled(message == nil)
        case .replyAll: button { open(model.reply(to: message, all: true)) }.disabled(message == nil)
        case .forward: button { Task { open(await model.forward(message)) } }.disabled(message == nil)
        case .archive: button { model.archive(cs) }.disabled(!isInInbox)
        case .delete: button { model.trash(cs) }
        case .junk: button(model.selectionIsJunk ? "Not Junk" : "Move to Junk") { model.junk(cs) }
        case .flag:
            let on = cs.allSatisfy(\.isFlagged)
            button(on ? "Unflag" : "Flag", on ? "flag.fill" : nil) { model.toggleFlag(cs) }
        case .read:
            let unread = cs.contains(where: \.isUnread)
            button(unread ? "Mark as Read" : "Mark as Unread", unread ? nil : "envelope.badge") { model.toggleRead(cs) }
        case .inbox: button { model.moveToInbox(cs) }.disabled(isInInbox)
        case .print: button { Task { await model.printMessages(cs.flatMap(\.messages)) } }
        case .due: menu { DueMenu(conversations: cs, anchor: anchor) }
        case .snooze: menu { SnoozeMenu(conversations: cs, anchor: anchor) }.disabled(!isInInbox)
        case .expiry: menu { ExpiryMenu(conversations: cs, anchor: anchor) }
        case .label: menu { LabelMenus(conversations: cs, anchor: anchor) }
        case .separator, .space, .flexibleSpace: EmptyView()
        }
    }

    private func open(_ d: ComposeDraft?) { if let d { openWindow(id: "compose", value: model.open(d)) } }

    @ViewBuilder private func button(_ title: String? = nil, _ icon: String? = nil, _ run: @escaping () -> Void) -> some View {
        let title = title ?? action.title
        let button = Button(action: run) { SwiftUI.Label(title, systemImage: icon ?? action.icon) }
        if inMenu { button } else { button.buttonStyle(FlatButtonStyle()).help(title) }
    }

    @ViewBuilder private func menu(@ViewBuilder _ content: () -> some View) -> some View {
        if inMenu {
            Menu { content() } label: { SwiftUI.Label(action.title, systemImage: action.icon) }
        } else {
            FlatMenu(title: action.title, icon: action.icon) { content() }
                .modifier(PromptPopover(anchor: anchor) { action.asks($0) })
        }
    }
}

/// The popover of a question asked from this header, at the icon it came from, or else at the whole row.
private struct PromptPopover: ViewModifier {
    @Environment(AppModel.self) private var model
    let anchor: String
    let isHere: (Prompt.Kind) -> Bool

    func body(content: Content) -> some View {
        content.popover(item: Binding(get: { prompt }, set: { if $0 == nil, prompt != nil { model.prompt = nil } }), arrowEdge: .bottom) { PromptView(prompt: $0) }
    }

    private var prompt: Prompt? { model.prompt.flatMap { $0.row == anchor && isHere($0.kind) ? $0 : nil } }
}

// MARK: Customizing

/// The actions while they are being arranged: they can be dragged, but do nothing.
private struct EditableActions: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let actions = model.actions
        FlowRow(spacing: 1) {
            ForEach(Array(actions.items.enumerated()), id: \.element.id) { i, item in
                EditableAction(item: item, index: i)
            }
            if actions.items.isEmpty { Text("Drag actions here").font(.system(size: 11)).foregroundStyle(.secondary).frame(height: 24).padding(.horizontal, 6) }
        }
        .padding(2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .overlay { RoundedRectangle(cornerRadius: Style.radius).strokeBorder(Style.line, style: .init(lineWidth: 1, dash: [4, 3])) }
        .dropDestination(for: String.self) { dragged, _ in dragged.first.map { actions.drop($0) } ?? false }
    }
}

private struct EditableAction: View {
    @Environment(AppModel.self) private var model
    let item: MessageActions.Item
    let index: Int
    @State private var isTarget = false

    var body: some View {
        let width = max(item.action.width, 20)
        ActionFace(action: item.action, isInBar: true).frame(width: width, height: 24)
            .contentShape(.rect)
            .overlay(alignment: .leading) { if isTarget { Color.accentColor.frame(width: 2) } }
            .draggable(MessageActions.drag(item)) { ActionFace(action: item.action).frame(width: width, height: 24) }
            .dropDestination(for: String.self) { dragged, at in
                dragged.first.map { model.actions.drop($0, at: at.x < width / 2 ? index : index + 1) } ?? false
            } isTargeted: { isTarget = $0 }
            .contextMenu { Button("Remove “\(item.action.title)”") { model.actions.remove(item) } }
            .help(item.action.title)
            .accessibilityElement().accessibilityLabel(item.action.title)
            .accessibilityAction(named: "Remove") { model.actions.remove(item) }
    }
}

private struct ActionFace: View {
    let action: MessageAction
    /// As in the header, menus have an arrow.
    var isInBar = false

    var body: some View {
        switch action {
        case .separator: Color.secondary.opacity(0.6).frame(width: 1, height: 16)
        case .space, .flexibleSpace:
            RoundedRectangle(cornerRadius: 3).strokeBorder(Color.secondary.opacity(0.6), lineWidth: 1).frame(width: action == .space ? 16 : 20, height: 18)
                .overlay { if action == .flexibleSpace { Image(systemName: "arrow.left.and.right").font(.system(size: 9)).foregroundStyle(.secondary) } }
        default:
            HStack(spacing: 4) {
                Image(systemName: action.icon).font(.system(size: 13)).frame(width: isInBar && action.isMenu ? 18 : nil)
                if isInBar, action.isMenu { Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)) }
            }
            .opacity(0.75)
        }
    }
}

/// Like the sheet for customizing a toolbar, but below the messages, which stay usable.
struct ActionPalette: View {
    @Environment(AppModel.self) private var model
    /// There is no message to drag the actions to, so it brings a place for them.
    let hasOwnBar: Bool

    var body: some View {
        let actions = model.actions
        VStack(alignment: .leading, spacing: 10) {
            if hasOwnBar { EditableActions() }
            Text("Drag your favorite actions into the message header…").font(.system(size: 12))
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 74), spacing: 4)], spacing: 6) {
                ForEach(MessageAction.allCases, id: \.self) { a in
                    Button { actions.drop(MessageActions.drag(a)) } label: {
                        VStack(spacing: 2) {
                            ActionFace(action: a).frame(height: 24)
                            Text(a.title).font(.system(size: 10)).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 3).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .draggable(MessageActions.drag(a)) { ActionFace(action: a).frame(width: 38, height: 24) }
                    .help("Add \(a.title)")
                }
            }
            Text("…or drag the default set into the header.").font(.system(size: 12))
            HStack {
                Button { actions.drop(MessageActions.dragStandard) } label: { standard }
                    .buttonStyle(.plain).draggable(MessageActions.dragStandard) { standard }
                    .help("Use the default set").accessibilityLabel("Use the default set")
                Spacer(minLength: 8)
            }
            HStack(alignment: .firstTextBaseline) {
                Text("Drag an action out of the header to remove it.").font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button("Done") { actions.isCustomizing = false }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(14)
        .frame(maxWidth: 560)
        .background(Style.content, in: .rect(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Style.line, lineWidth: 1) }
        .shadow(color: .black.opacity(0.2), radius: 12, y: 4)
        .padding(12)
    }

    private var standard: some View {
        HStack(spacing: 1) {
            ForEach(Array(MessageAction.standard.enumerated()), id: \.offset) { _, a in
                if a == .space { Color.clear.frame(width: 6, height: 1) } else { ActionFace(action: a).frame(width: 20, height: 24) }
            }
        }
        .padding(.horizontal, 6)
        .overlay { RoundedRectangle(cornerRadius: Style.radius).strokeBorder(Style.line, lineWidth: 1) }
        .contentShape(.rect)
    }
}
