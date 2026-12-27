import MailCore
import UserNotifications

/// Tells the user about new mail once it has been judged, so fleeting mail can stay quiet.
@MainActor final class Notifier: NSObject {
    enum Response { case open, reply, archive }

    static let alertsForFleeting = "alertsForFleeting", alertsForCodes = "alertsForCodes"
    private static let category = "mail", reply = "reply", archive = "archive"

    private let store: MailStore
    private var respond: (String, Response) -> Void = { _, _ in }
    /// New mail that hasn't been judged yet.
    private var waiting: Set<String> = []
    /// A burst of mail shouldn't bury the user in alerts.
    private var left = 0

    init(store: MailStore) { self.store = store }

    func start(respond: @escaping (String, Response) -> Void) {
        self.respond = respond
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories([UNNotificationCategory(identifier: Self.category, actions: [
            UNNotificationAction(identifier: Self.reply, title: "Reply", options: .foreground),
            UNNotificationAction(identifier: Self.archive, title: "Archive"),
        ], intentIdentifiers: [])])
    }

    func requestPermission() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
    }

    func received(_ new: [MessageRecord]) {
        if waiting.isEmpty { left = 4 }
        waiting.formUnion(new.map(\.id))
        check()
        // With a lot of mail the model takes a while. Better one alert too many than one too late.
        let ids = Set(new.map(\.id))
        Task {
            try? await Task.sleep(for: .seconds(60))
            check(ids, waits: false)
        }
    }

    /// - waits: leave out mail that hasn't been judged yet.
    func check(_ only: Set<String>? = nil, waits: Bool = true) {
        let ids = only.map(waiting.intersection) ?? waiting
        guard !ids.isEmpty else { return }
        for m in ids.compactMap(store.message).sorted(by: { $0.received > $1.received }) {
            let wanted = wantsAlert(m)
            if wanted == nil, waits { continue }
            waiting.remove(m.id)
            guard wanted != false, left > 0, MailView.inbox.contains(m), !m.seen else { continue }
            left -= 1
            show(m)
        }
        waiting = waiting.filter { store.message($0) != nil }
    }

    /// nil = not known yet
    private func wantsAlert(_ m: MessageRecord) -> Bool? {
        let settings = UserDefaults.standard
        if settings.bool(forKey: Self.alertsForFleeting) { return true }
        guard let e = m.expiry, e.category != .unassessed else { return nil }
        guard e.category == .fleeting else { return true }
        return settings.object(forKey: Self.alertsForCodes) as? Bool ?? true && BuiltInRules(m, part: store.part(of: m)).isSignInHelp
    }

    /// Mail that was snoozed is back.
    func returned(_ m: MessageRecord) { show(m, note: "Snoozed until now") }

    private func show(_ m: MessageRecord, note: String? = nil) {
        let c = UNMutableNotificationContent()
        c.title = m.from.display
        c.subtitle = m.subject
        c.body = note ?? String(m.snippet.prefix(120))
        c.sound = .default
        c.threadIdentifier = m.threadKey
        c.categoryIdentifier = Self.category
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: m.id, content: c, trigger: nil))
    }
}

extension Notifier: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let id = response.notification.request.identifier, action = response.actionIdentifier
        Task { @MainActor in
            switch action {
            case Self.archive: respond(id, .archive)
            case Self.reply: respond(id, .reply)
            case UNNotificationDefaultActionIdentifier: respond(id, .open)
            default: break
            }
            completionHandler()
        }
    }
}
