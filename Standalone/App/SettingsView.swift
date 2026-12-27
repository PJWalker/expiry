import MailCore
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") { GeneralPane() }
            Tab("Accounts", systemImage: "at") { AccountsPane() }
            Tab("Expiry", systemImage: "hourglass") { ExpiryPane() }
            Tab("Senders", systemImage: "person.2") { SendersPane() }
            Tab("Rules", systemImage: "line.3.horizontal.decrease.circle") { RulesPane() }
            Tab("Log", systemImage: "list.bullet.rectangle") { LogPane() }
        }
        .frame(width: 720, height: 460)
    }
}

private struct AccountsPane: View {
    @Environment(AppModel.self) private var model
    @State private var adding = false
    @State private var removing: Account?

    var body: some View {
        Form {
            ForEach(model.accounts) { a in
                LabeledContent {
                    if a.usesMicrosoft { Button("Sign In Again…") { Task { await model.signInAgain(a) } } }
                    Button("Remove…") { removing = a }
                } label: {
                    Text(a.label)
                    Text("\(a.address.email) · \(a.imap.host)\(model.isGmail(a.id) ? " · Gmail labels" : "")")
                    if let p = model.problems[a.id] { Text(p) }
                }
            }
            Button("Add Account…") { adding = true }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $adding) { AddAccountView() }
        .confirmationDialog("Remove “\(removing?.label ?? "")”?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("Remove", role: .destructive) { if let removing { model.remove(removing) } }
        } message: { Text("Its mail stays on the server. Due dates, snoozing and expiry decisions are kept only on this Mac and will be lost.") }
    }
}

struct AddAccountView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = NSFullUserName()
    @State private var email = ""
    @State private var password = ""
    @State private var username = ""
    @State private var provider = Provider.gmail
    @State private var imapHost = ""
    @State private var imapPort = 993
    @State private var smtpHost = ""
    @State private var smtpPort = 465
    @State private var smtpSecurity = ConnectionSecurity.tls
    @State private var isChecking = false
    @State private var problem: String?

    var body: some View {
        Form {
            Section("Add an Account") {
                Picker("Type", selection: $provider) { ForEach(Provider.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                TextField("Your name", text: $name)
                TextField("Email address", text: $email, prompt: provider == .microsoft ? Text("Optional") : nil)
                if provider == .microsoft {
                    Text(MicrosoftSignIn.clientID == nil
                         ? "This copy of Expiry isn't registered with Microsoft yet. The README explains how."
                         : "You sign in on Microsoft's own page. A work or school account may need an administrator's approval.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    SecureField(provider == .other ? "Password" : "App password", text: $password)
                }
                if let help = provider.passwordHelp {
                    LabeledContent("\(provider.rawValue) needs an app password, not your normal one.") {
                        Link("Create One…", destination: help)
                    }.font(.caption).foregroundStyle(.secondary)
                }
            }
            if provider == .other {
                Section("Servers") {
                    TextField("User name", text: $username, prompt: Text("Same as email address"))
                    TextField("Incoming (IMAP)", text: $imapHost)
                    TextField("IMAP port (TLS)", value: $imapPort, format: .number.grouping(.never))
                    TextField("Outgoing (SMTP)", text: $smtpHost)
                    Picker("SMTP security", selection: $smtpSecurity) {
                        Text("TLS").tag(ConnectionSecurity.tls)
                        Text("STARTTLS").tag(ConnectionSecurity.startTLS)
                    }
                    TextField("SMTP port", value: $smtpPort, format: .number.grouping(.never))
                }
            }
            if let problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
        }
        .formStyle(.grouped)
        .disabled(isChecking)
        .frame(width: 480)
        .onChange(of: email) { old, new in
            let guess = Provider.guess(email: new)
            if guess != .other { provider = guess }
            // Follow the address until the user types a server of their own.
            let was = Provider.other.servers(for: old), now = Provider.other.servers(for: new)
            if imapHost.isEmpty || imapHost == was.imap.host { imapHost = now.imap.host }
            if smtpHost.isEmpty || smtpHost == was.smtp.host { smtpHost = now.smtp.host }
        }
        .onChange(of: smtpSecurity) { smtpPort = smtpSecurity == .tls ? 465 : 587 }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button(isChecking ? "Checking…" : provider == .microsoft ? "Sign In…" : "Sign In") { Task { await add() } }
                    .disabled(isChecking || !canSignIn)
            }
        }
    }

    private var canSignIn: Bool {
        // Microsoft's page asks for the address if it's left out here.
        if provider == .microsoft { return MicrosoftSignIn.clientID != nil && (email.isEmpty || Address(email: email).isValid) }
        return Address(email: email).isValid && !password.isEmpty
    }

    private func add() async {
        isChecking = true
        problem = nil
        defer { isChecking = false }
        if provider == .microsoft {
            do { if try await model.addMicrosoft(name: name, email: email) { dismiss() } } catch { problem = error.localizedDescription }
            return
        }
        var (imap, smtp) = provider.servers(for: email)
        if provider == .other {
            imap = .init(host: imapHost, port: imapPort, security: .tls)
            smtp = .init(host: smtpHost, port: smtpPort, security: smtpSecurity)
        }
        // Google shows app passwords in groups of four, with spaces that aren't part of them.
        let secret = provider == .gmail ? password.filter { !$0.isWhitespace } : password
        let user = provider == .other && !username.isEmpty ? username : email
        let account = Account(label: provider == .other ? email : provider.rawValue, address: Address(name: name, email: email),
                              username: user, imap: imap, smtp: smtp)
        do {
            try await model.add(account, password: secret)
            dismiss()
        } catch { problem = error.localizedDescription }
    }
}

private struct ExpiryPane: View {
    @Environment(AppModel.self) private var model
    @AppStorage("rescanDays") private var days = 30

    var body: some View {
        Form {
            Section {
                LabeledContent("On-device model", value: OnDeviceAssessor().unavailableReason ?? "Ready")
            } footer: {
                Text("New Inbox mail is judged on this Mac: fleeting mail is archived after a day, mail about a date is archived the day after it, and anything that needs you stays. Flagged mail and mail with a due date never expires. Nothing is deleted.")
            }
            Section {
                Picker("Mail from", selection: $days) {
                    Text("Last 7 days").tag(7)
                    Text("Last 30 days").tag(30)
                    Text("Last 90 days").tag(90)
                    Text("Whole Inbox").tag(0)
                }
                Button(model.isAssessing ? "Assessing…" : "Assess Existing Inbox") { Task { await model.assessExisting(days: days == 0 ? nil : days) } }
                    .disabled(model.isAssessing)
            } footer: {
                Text("Mail that was there before you added the account is left alone until you do this. Nothing is archived for at least 24 hours, so you can check the Expiring list first.")
            }
        }
        .formStyle(.grouped)
    }
}

private struct SendersPane: View {
    @Environment(AppModel.self) private var model
    @State private var search = ""
    @State private var newSender = ""

    private struct Row: Identifiable {
        var id: String
        var count: Int
        var rule: Rule?
    }

    private var rows: [Row] {
        _ = model.revision
        var counts: [String: Int] = [:]
        for m in model.store.messages(where: { $0.isInInbox }) { counts[m.from.email.lowercased(), default: 0] += 1 }
        let rules = model.store.rules
        for r in rules { if let s = r.sender { counts[s, default: 0] += 0 } }
        return counts.map { a, n in Row(id: a, count: n, rule: rules.first { $0.sender == a }) }
            .filter { search.isEmpty || $0.id.contains(search.lowercased()) }
            .sorted { ($0.rule == nil ? 1 : 0, -$0.count, $0.id) < ($1.rule == nil ? 1 : 0, -$1.count, $1.id) }
    }

    var body: some View {
        VStack(spacing: 0) {
            Table(rows) {
                TableColumn("Sender", value: \.id)
                TableColumn("In Inbox") { Text("\($0.count)") }.width(60)
                TableColumn("Expiry") { r in
                    Picker("", selection: Binding(get: { r.rule?.outcome ?? .assess }, set: { save(r, outcome: $0) })) {
                        ForEach([Rule.Outcome.assess, .fleeting, .keep], id: \.self) { Text($0.label).tag($0) }
                        if r.rule?.outcome == .afterDays { Text("Expire after \(r.rule!.days) days").tag(Rule.Outcome.afterDays) }
                    }.labelsHidden()
                }.width(min: 160)
                TableColumn("Older messages") { r in
                    Picker("", selection: Binding(get: { r.rule?.supersede ?? .assess }, set: { save(r, supersede: $0) })) {
                        ForEach(Rule.Supersede.allCases, id: \.self) { Text($0.label).tag($0) }
                    }.labelsHidden()
                }.width(min: 170)
            }
            Divider()
            HStack {
                TextField("Add a sender's address", text: $newSender).onSubmit(add).frame(width: 220)
                Button("Add", action: add).disabled(!Address(email: newSender).isValid)
                Spacer()
                TextField("Filter", text: $search).frame(width: 160)
            }.padding(10)
            Divider()
            HStack {
                @Bindable var avatars = model.avatars
                Toggle("Show logos from senders' websites", isOn: $avatars.fetchesLogos)
                    .help("Each logo is fetched once, from the organisation's own site, and kept on this Mac.")
                Spacer()
            }.padding(10)
        }
    }

    private func save(_ r: Row, outcome: Rule.Outcome? = nil, supersede: Rule.Supersede? = nil) {
        let o = outcome ?? r.rule?.outcome ?? .assess
        model.store.setSenderRule(r.id, outcome: o == .assess ? nil : o, days: r.rule?.days ?? 7, supersede: supersede ?? r.rule?.supersede ?? .assess)
    }

    private func add() {
        guard Address(email: newSender).isValid else { return }
        model.store.setSenderRule(newSender, outcome: .fleeting)
        newSender = ""
    }
}

private struct RulesPane: View {
    @Environment(AppModel.self) private var model
    @State private var rules: [Rule] = []

    var body: some View {
        VStack(spacing: 0) {
            List {
                ForEach($rules) { $r in
                    HStack {
                        Toggle("", isOn: $r.enabled).labelsHidden()
                        Picker("", selection: $r.field) { ForEach(Rule.Field.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) } }.frame(width: 90)
                        Picker("", selection: $r.op) { ForEach(Rule.Op.allCases, id: \.self) { Text($0.label).tag($0) } }.frame(width: 105)
                        TextField("Text", text: $r.value)
                        Picker("", selection: $r.outcome) { ForEach(Rule.Outcome.allCases, id: \.self) { Text($0.label).tag($0) } }.frame(width: 175)
                        if r.outcome == .afterDays { Stepper("\(r.days)d", value: $r.days, in: 1...365) }
                        Button { rules.removeAll { $0.id == r.id } } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.plain).help("Remove rule").accessibilityLabel("Remove rule")
                    }.labelsHidden()
                }
                .onMove { rules.move(fromOffsets: $0, toOffset: $1) }
            }
            Divider()
            HStack {
                Button("Add Rule") { rules.append(Rule()) }
                Spacer()
                Text("The first rule that matches decides. Rules apply to new mail.").font(.caption).foregroundStyle(.secondary)
            }.padding(10)
        }
        .onAppear { rules = model.store.rules }
        // Rules can also change elsewhere, e.g. "Always for this sender" in the main window.
        .onChange(of: model.revision) { if rules != model.store.rules { rules = model.store.rules } }
        .onChange(of: rules) { if rules != model.store.rules { model.store.rules = rules } }
    }
}

private struct LogPane: View {
    @Environment(AppModel.self) private var model
    @AppStorage("logDecisions") private var isOn = true
    @State private var entries: [LogEntry] = []
    @State private var search = ""

    private var shown: [LogEntry] {
        search.isEmpty ? entries : entries.filter { "\($0.subject) \($0.from) \($0.event.rawValue) \($0.detail ?? "")".localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        VStack(spacing: 0) {
            Table(shown) {
                TableColumn("Date") { Text($0.date.formatted(date: .numeric, time: .shortened)) }.width(130)
                TableColumn("Event") { Text($0.event.rawValue.capitalized) }.width(80)
                TableColumn("Subject") { Text($0.subject).help($0.from) }
                TableColumn("Details") { e in Text([e.category?.label, e.detail].compactMap { $0 }.joined(separator: ": ")).help(e.detail ?? "") }
            }
            Divider()
            HStack {
                Toggle("Keep a log", isOn: $isOn)
                Spacer()
                TextField("Filter", text: $search).frame(width: 160)
                Button("Clear Log") { model.store.clearLog(); entries = [] }.disabled(entries.isEmpty)
            }.padding(10)
        }
        .onAppear { entries = model.store.logEntries() }
        .onChange(of: model.revision) { entries = model.store.logEntries() }
        .onChange(of: isOn) { model.store.loggingEnabled = isOn }
    }
}
