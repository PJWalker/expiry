import MailCore
import SwiftUI

@main
struct ExpiryApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    private var model: AppModel { delegate.model }

    var body: some Scene {
        Window("Expiry", id: "main") {
            MainView()
                .environment(model)
                .frame(minWidth: 900, minHeight: 420)
        }
        .defaultSize(width: 1160, height: 720)
        .defaultLaunchBehavior(.presented)
        .windowToolbarStyle(.unifiedCompact(showsTitle: false))
        .commands { MailCommands(model: model) }

        WindowGroup("New Message", id: "compose", for: UUID.self) { $id in
            ComposeView(id: id).environment(model)
        }
        .defaultSize(width: 640, height: 520)
        .windowToolbarStyle(.unifiedCompact(showsTitle: false))
        .restorationBehavior(.disabled)
        .commandsRemoved()

        Settings {
            SettingsView().environment(model)
        }
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()

    /// Not left to the main window: without one, mail would neither arrive nor expire.
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Set before launching ends, or a click on a notification that launched the app is lost.
        model.notifier.start { [model] in model.respond(to: $0, $1) }
        if LoginItem.launchedApp { NSApp.hide(nil) }
        Task { await model.start() }
    }

    /// Expiry only runs while the app does, so closing the window mustn't quit it.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard mayLoseUnsent(), mayLeaveScheduled() else { return .terminateCancel }
        guard !model.outbox.pending.isEmpty else { return .terminateNow }
        // Held back for Undo Send. As far as the user knows, these have been sent.
        let failed = model.outbox.failed.count
        let sending = Task { await model.outbox.flush() }
        Task {
            for _ in 0..<100 where !model.outbox.pending.isEmpty && model.outbox.pending.allSatisfy({ $0.delay == nil }) {
                try? await Task.sleep(for: .milliseconds(200))
            }
            sending.cancel()
            let isSent = model.outbox.failed.count == failed
            sender.reply(toApplicationShouldTerminate: isSent && mayLeavePending())
        }
        return .terminateLater
    }

    private func mayLeavePending() -> Bool {
        let n = model.outbox.pending.count
        guard n > 0 else { return true }
        return ask(n == 1 ? "A message hasn't been sent yet." : "\(n) messages haven't been sent yet.",
                   "The mail server can't be reached or hasn't answered. Expiry tries again when you next open it.", "Quit")
    }

    private func mayLeaveScheduled() -> Bool {
        guard let next = model.outbox.scheduled.first else { return true }
        let n = model.outbox.scheduled.count
        return ask(n == 1 ? "A message is scheduled for \(Dates.full(next.sendAt))." : "\(n) messages are scheduled, the first for \(Dates.full(next.sendAt)).",
                   "Expiry can only send while it's open. If you quit, anything overdue goes out when you next open it.", "Quit")
    }

    private func mayLoseUnsent() -> Bool {
        let n = model.unsent.count
        return n == 0 || ask(n == 1 ? "You have an unsent message." : "You have \(n) unsent messages.",
                             "Close its window first to keep it in Drafts. If you quit now, it will be lost.", "Quit Anyway")
    }

    private func ask(_ title: String, _ text: String, _ quit: String) -> Bool {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.addButton(withTitle: "Cancel")
        a.addButton(withTitle: quit)
        return a.runModal() != .alertFirstButtonReturn
    }
}

extension FocusedValues {
    /// Set while the main window is in front. Its commands mustn't act on mail behind a message being written.
    @Entry var isMailWindow: Bool?
}

/// Menus and shortcuts follow Mail.
struct MailCommands: Commands {
    @Bindable var model: AppModel
    @Environment(\.openWindow) private var openWindow
    @FocusedValue(\.isMailWindow) private var isMailWindow

    private func compose(_ draft: ComposeDraft?) {
        if let draft { openWindow(id: "compose", value: model.open(draft)) }
    }

    /// Commands with a shortcut check this when they run instead of being greyed out: SwiftUI doesn't refresh
    /// that until a menu is opened, and until then the shortcuts did nothing.
    private var isInFront: Bool { NSApp.keyWindow?.identifier?.rawValue.hasPrefix("main") == true }

    private func onSelection(_ action: () -> Void) {
        if isInFront, !model.selected.isEmpty { action() } else { NSSound.beep() }
    }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Message") { compose(model.newDraft()) }.keyboardShortcut("n")
                .disabled(model.accounts.isEmpty)
        }
        CommandGroup(after: .textEditing) {
            Button("Search Mail") { if isInFront { model.searchRequests += 1 } }
                .keyboardShortcut("f", modifiers: [.command, .option])
        }
        TextFormattingCommands()   // Format menu: bold, italic, fonts, alignment
        ToolbarCommands()   // Customize Toolbar…
        CommandGroup(after: .toolbar) {
            ArrangeMenu(model: model)
            Button(model.showsConversations ? "Show Messages Separately" : "Organize by Conversation") { model.showsConversations.toggle() }
            Divider()
        }
        CommandMenu("Mailbox") {
            Button("Get All New Mail") { Task { await model.refresh(full: true) } }.keyboardShortcut("n", modifiers: [.command, .shift])
            Button("Assess Inbox Now") { Task { await model.runExpiry() } }
            Divider()
            ForEach(Array(MailView.favorites.enumerated()), id: \.offset) { i, view in
                Button("Go to \(view.title)") { model.select(.init(accountID: nil, view: view)) }
                    .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")))
            }
        }
        CommandMenu("Message") {
            let none = model.selected.isEmpty || isMailWindow != true
            Button("Reply") { onSelection { compose(model.reply(all: false)) } }.keyboardShortcut("r")
            Button("Reply All") { onSelection { compose(model.reply(all: true)) } }.keyboardShortcut("r", modifiers: [.command, .shift])
            Button("Forward") { onSelection { Task { compose(await model.forward()) } } }.keyboardShortcut("f", modifiers: [.command, .shift])
            Button("Undo Send") {
                if let m = model.outbox.pending.last, let id = model.takeBack(m.id) { openWindow(id: "compose", value: id) }
            }
            .disabled(model.outbox.pending.isEmpty)
            Divider()
            Button(model.selectionIsUnread ? "Mark as Read" : "Mark as Unread") { onSelection { model.toggleRead() } }
                .keyboardShortcut("u", modifiers: [.command, .shift])
            Button(model.selectionIsFlagged ? "Unflag" : "Flag") { onSelection { model.toggleFlag() } }
                .keyboardShortcut("l", modifiers: [.command, .shift])
            Button(model.selectionIsJunk ? "Not Junk" : "Move to Junk") { onSelection { model.junk() } }
                .keyboardShortcut("j", modifiers: [.command, .shift])
            Divider()
            Button("Archive") { onSelection { model.archive() } }.keyboardShortcut("a", modifiers: [.command, .control])
            Button("Move to Inbox") { model.moveToInbox() }.disabled(none || model.selectionIsInInbox)
            // No ⌘⌫ here: while typing in the search field it means "delete to the start of the line".
            Button("Delete") { model.trash() }.disabled(none)
            Divider()
            Menu("Expiry") { ExpiryMenu(conversations: model.selected).environment(model) }.disabled(none)
            Menu("Due Date") { DueMenu(conversations: model.selected).environment(model) }.disabled(none)
            Menu("Snooze") { SnoozeMenu(conversations: model.selected).environment(model) }.disabled(none || !model.selectionIsInInbox)
        }
    }
}

extension MailView {
    static let favorites: [MailView] = [.inbox, .flagged, .due, .expiring, .drafts, .sent, .all, .snoozed]

    var icon: String {
        switch self {
        case .inbox: "tray"
        case .flagged: "flag"
        case .due: "calendar"
        case .snoozed: "clock"
        case .expiring: "hourglass"
        case .expired: "hourglass.bottomhalf.filled"
        case .sent: "paperplane"
        case .drafts: "doc"
        case .all: "tray.full"
        case .junk: "xmark.bin"
        case .trash: "trash"
        case .label: "tag"
        }
    }
}
