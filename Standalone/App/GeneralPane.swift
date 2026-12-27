import AppKit
import ServiceManagement
import SwiftUI

/// Opening the app when the user logs in. macOS keeps the setting, and the user can also change it in System Settings.
@MainActor enum LoginItem {
    static var status: SMAppService.Status { SMAppService.mainApp.status }

    static func set(_ on: Bool) throws {
        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    }

    /// Whether macOS opened the app at login. Only known while it finishes launching.
    static var launchedApp: Bool {
        guard let e = NSAppleEventManager.shared().currentAppleEvent, e.eventID == kAEOpenApplication else { return false }
        return e.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }
}

struct GeneralPane: View {
    @AppStorage(Notifier.alertsForFleeting) private var alertsForFleeting = false
    @AppStorage(Notifier.alertsForCodes) private var alertsForCodes = true
    @State private var login = LoginItem.status
    @State private var problem: String?

    var body: some View {
        Form {
            Section {
                Toggle("Open at login", isOn: Binding(get: { login == .enabled || login == .requiresApproval }, set: setLogin))
                if login == .requiresApproval {
                    LabeledContent("macOS needs you to allow this.") {
                        Button("Open Login Items…") { SMAppService.openSystemSettingsLoginItems() }
                    }
                }
                if let problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
            } footer: {
                Text("Mail only arrives and expires, and snoozed mail only comes back, while Expiry is open. At login it opens without showing its window.")
            }
            Section {
                Toggle("Alert me about fleeting mail", isOn: $alertsForFleeting)
                Toggle("Always alert me about sign-in codes and links", isOn: $alertsForCodes).disabled(alertsForFleeting)
            } header: { Text("Notifications") } footer: {
                Text("An alert waits until the message has been judged, for a minute at most.")
            }
        }
        .formStyle(.grouped)
        .onAppear { login = LoginItem.status }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in login = LoginItem.status }
    }

    private func setLogin(_ on: Bool) {
        problem = nil
        do { try LoginItem.set(on) } catch { problem = error.localizedDescription }
        login = LoginItem.status
    }
}
