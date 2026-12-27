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
        AttachmentFiles.removeAll()
        // Set before launching ends, or a click on a notification that launched the app is lost.
        model.notifier.start { [model] in model.respond(to: $0, $1) }
        if LoginItem.launchedApp { NSApp.hide(nil) }
        Task { await model.start() }
    }

    /// Expiry only runs while the app does, so closing the window mustn't quit it.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !model.outbox.pending.isEmpty else { return .terminateNow }
        // Held back for Undo Send. As far as the user knows, these have been sent.
        let failed = model.outbox.failed.count
        let sending = Task { await model.outbox.flush() }
        Task {
            for _ in 0..<100 where !model.outbox.pending.isEmpty && model.outbox.pending.allSatisfy({ $0.delay == nil }) {
                try? await Task.sleep(for: .milliseconds(200))
            }
            sending.cancel()
            // A message the server refused needs the user, so the app stays open and shows it.
            sender.reply(toApplicationShouldTerminate: model.outbox.failed.count == failed)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) { model.prepareToQuit() }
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
            Divider()
            Button("Find in Messages…") { onSelection { model.finder.show() } }.keyboardShortcut("f")
            Button("Find Next") { onSelection { model.finder.step(1) } }.keyboardShortcut("g")
            Button("Find Previous") { onSelection { model.finder.step(-1) } }.keyboardShortcut("g", modifiers: [.command, .shift])
        }
        CommandGroup(replacing: .printItem) {
            Button("Print…") { onSelection { Task { await model.printMessages() } } }.keyboardShortcut("p")
        }
        TextFormattingCommands()   // Format menu: bold, italic, fonts, alignment
        CommandGroup(after: .toolbar) {
            Button("Customize Message Actions…") { openWindow(id: "main"); model.actions.isCustomizing = true }
            Divider()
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
