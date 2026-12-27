import MailCore
import SwiftUI
import UniformTypeIdentifiers

struct ComposeView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let id: UUID?
    @State private var draft: ComposeDraft?
    @State private var original: ComposeDraft?
    @State private var editor = EditorController()
    @State private var showsBcc = false
    @State private var isSent = false
    @State private var problem: String?
    @State private var picksFiles = false
    @State private var picksTime = false
    @State private var pickedTime: Date?
    @State private var namesTemplate = false
    @State private var templateName = ""
    @FocusState private var focus: Field?
    enum Field { case to, cc, bcc, subject }

    var body: some View {
        Group {
            if draft != nil { content } else { Color.clear }
        }
        .onAppear {
            guard draft == nil else { return }
            guard let id, let d = model.draft(id) else { dismiss(); return }
            draft = d
            original = d
            showsBcc = !d.bcc.isEmpty
            if d.to.isEmpty { focus = .to }
        }
        .task { await model.loadAddressBook() }
        .onChange(of: hasChanges) { if let draft, !isSent { model.setUnsent(draft.id, hasChanges) } }
        .onDisappear {
            guard !isSent, let draft, hasChanges else { return }
            Task { await model.keep(draft) }
        }
    }

    private var hasChanges: Bool {
        guard let d = draft, let o = original else { return false }
        return d.needsSaving || d.message != o.message || d.text != o.text || d.to != o.to || d.cc != o.cc || d.bcc != o.bcc
    }

    private var content: some View {
        let d = Binding(get: { draft! }, set: { draft = $0 })
        return VStack(spacing: 0) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 0) {
                line("To:") { addresses(d.to, .to) }
                line("Cc:") { addresses(d.cc, .cc) }
                if showsBcc { line("Bcc:") { addresses(d.bcc, .bcc) } }
                line("Subject:") {
                    TextField("", text: d.message.subject).textFieldStyle(.plain).focused($focus, equals: .subject)
                        .onSubmit { editor.focus() }
                }
                if model.accounts.count > 1 {
                    GridRow {
                        Text("From:").foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                        Picker("", selection: d.accountID) {
                            ForEach(model.accounts) { Text($0.address.full).tag($0.id) }
                        }.labelsHidden().fixedSize()
                    }.font(.system(size: 13)).padding(.vertical, 2)
                    HLine()
                }
            }
            .padding(.horizontal, 14)
            // The insertion point goes above the signature and the quoted text, as in Mail.
            RichTextEditor(text: d.text, controller: editor, startsFocused: !d.wrappedValue.to.isEmpty, attach: attach)
            if !d.wrappedValue.message.attachments.isEmpty {
                HLine()
                FlowRow {
                    ForEach(d.wrappedValue.message.attachments) { a in
                        Button { draft?.message.attachments.removeAll { $0.id == a.id } } label: {
                            Label("\(a.name) (\(a.data.count.formatted(.byteCount(style: .file))))", systemImage: "xmark.circle")
                        }.help("Remove \(a.name)")
                    }
                }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .navigationTitle(d.wrappedValue.message.subject.isEmpty ? "New Message" : d.wrappedValue.message.subject)
        .background(Style.content)
        .frame(minWidth: 560, minHeight: 300)   // narrower, the toolbar would hide some buttons
        .toolbar {
            ToolbarItem(placement: .navigation) { FormatButtons(controller: editor) }
                .sharedBackgroundVisibility(.hidden)
            ToolbarSpacer(.flexible, placement: .primaryAction)
            ToolbarItem(placement: .primaryAction) { tools(d.wrappedValue) }
                .sharedBackgroundVisibility(.hidden)
        }
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .onChange(of: d.wrappedValue.accountID) { changeSignature() }
        .onChange(of: focus) { old, _ in if let old { completeOnlyMatch(old) } }
        .fileImporter(isPresented: $picksFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { attach(urls) }
        }
        .dropDestination(for: URL.self) { urls, _ in attach(urls.filter(\.isFileURL)); return true }
        .sheet(isPresented: $picksTime, onDismiss: {
            // Only now: the window can't close while the sheet is still closing.
            if let time = pickedTime { pickedTime = nil; send(at: time) }
        }) { SendTimeView { pickedTime = $0 } }
        .alert("Save as Template", isPresented: $namesTemplate) {
            TextField("Name", text: $templateName)
            Button("Save", action: saveTemplate).disabled(templateName.isEmpty)
            Button("Cancel", role: .cancel) {}
        } message: { Text("Saves the subject and text, without the signature and the quoted message.") }
        .alert("The message wasn't sent", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(problem ?? "") }
    }

    private func tools(_ d: ComposeDraft) -> some View {
        let isAddressed = !(d.to + d.cc + d.bcc).trimmingCharacters(in: .whitespaces).isEmpty
        return HStack(spacing: 1) {
            FlatMenu(title: "Templates", icon: "doc.text") {
                ForEach(model.writing.templates) { t in Button(t.name.isEmpty ? "Untitled" : t.name) { insert(t) } }
                if !model.writing.templates.isEmpty { Divider() }
                Button("Save as Template…") { templateName = d.message.subject; namesTemplate = true }
            }
            Button { showsBcc.toggle() } label: { Label("Bcc", systemImage: "eye.slash") }.help("Show or hide Bcc").accessibilityLabel("Show or hide Bcc")
            Button { picksFiles = true } label: { Label("Attach", systemImage: "paperclip") }
                .keyboardShortcut("a", modifiers: [.command, .shift]).help("Attach files").accessibilityLabel("Attach files")
            FlatMenu(title: "Send Later", icon: "clock") {
                ForEach(SendTime.suggestions(), id: \.title) { t in Button("\(t.title), \(Dates.full(t.date))") { send(at: t.date) } }
                Divider()
                Button("Other…") { picksTime = true }
            }.disabled(!isAddressed)
            Button { send() } label: { Label("Send", systemImage: "paperplane") }
                .keyboardShortcut("d", modifiers: [.command, .shift]).help("Send").accessibilityLabel("Send")
                .disabled(!isAddressed)
        }
        .buttonStyle(FlatButtonStyle())
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private func line(_ title: String, @ViewBuilder _ field: () -> some View) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            field()
        }.font(.system(size: 13)).padding(.vertical, 4)
        HLine()
    }

    // MARK: Addresses

    private func addresses(_ text: Binding<String>, _ field: Field) -> some View {
        TextField("", text: text).textFieldStyle(.plain).focused($focus, equals: field)
            .textInputSuggestions {
                if focus == field {
                    ForEach(suggestions(text.wrappedValue), id: \.email) { a in
                        Text(a.full).textInputCompletion(AddressBook.completing(text.wrappedValue, with: a))
                    }
                }
            }
            .onSubmit {
                if needsCompleting(text.wrappedValue), let a = suggestions(text.wrappedValue).first {
                    text.wrappedValue = AddressBook.completing(text.wrappedValue, with: a)
                }
            }
    }

    private func suggestions(_ text: String) -> [Address] {
        let (before, typed) = AddressBook.split(text)
        return model.addressBook.suggestions(for: typed, excluding: Address.parseList(before))
    }

    private func needsCompleting(_ text: String) -> Bool { Address.parseList(AddressBook.split(text).typed).contains { !$0.isValid } }

    /// Going on to the next field finishes a name, but only if there's no doubt who is meant.
    private func completeOnlyMatch(_ field: Field) {
        let path: WritableKeyPath<ComposeDraft, String>
        switch field {
        case .to: path = \.to
        case .cc: path = \.cc
        case .bcc: path = \.bcc
        case .subject: return
        }
        guard let text = draft?[keyPath: path], needsCompleting(text) else { return }
        let found = suggestions(text)
        if found.count == 1 { draft?[keyPath: path] = AddressBook.completing(text, with: found[0]) }
    }

    // MARK: Text

    private func changeSignature() {
        guard let d = draft, let new = RichText.replacingSignature(in: d.text, with: model.signature(d.accountID)) else { return }
        let wasChanged = hasChanges
        editor.perform { RichTextEditing.set(new, in: $0) }
        // Another signature alone is nothing worth keeping in Drafts.
        if !wasChanged, let text = draft?.text { original?.text = text }
    }

    private func insert(_ t: WritingSettings.Template) {
        if draft?.message.subject.isEmpty == true { draft?.message.subject = t.subject }
        editor.perform { RichTextEditing.insert(RichText.attributed(html: t.html), in: $0) }
    }

    private func saveTemplate() {
        guard let d = draft else { return }
        model.writing.templates.append(.init(name: templateName, subject: d.message.subject, html: RichText.html(RichText.written(d.text))))
    }

    private func attach(_ urls: [URL]) {
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let type = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
                draft?.message.attachments.append(.init(name: url.lastPathComponent, type: type, data: try Data(contentsOf: url)))
            } catch { problem = "“\(url.lastPathComponent)” couldn't be attached: \(error.localizedDescription)" }
        }
    }

    // MARK: Sending

    private func send(at date: Date? = nil) {
        guard let draft, !isSent else { return }   // never twice
        let all = [draft.to, draft.cc, draft.bcc].flatMap(Address.parseList)
        guard !all.isEmpty else { problem = "Add at least one recipient."; return }
        if let bad = all.first(where: { !$0.isValid }) { problem = "“\(bad.email)” isn't a valid address."; return }
        do {
            try model.send(draft, at: date)
            isSent = true
            dismiss()
        } catch { problem = error.localizedDescription }
    }
}

/// Any other time to send at.
private struct SendTimeView: View {
    @Environment(\.dismiss) private var dismiss
    let send: (Date) -> Void
    @State private var date = Calendar.current.nextDate(after: .now, matching: DateComponents(minute: 0), matchingPolicy: .nextTime) ?? .now

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Send Later").font(.headline)
            DatePicker("", selection: $date, in: Date.now..., displayedComponents: .date).datePickerStyle(.graphical).labelsHidden()
            DatePicker("Time", selection: $date, displayedComponents: .hourAndMinute)
            Text("Sent while Expiry is open, or else when you next open it.").font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Schedule") { send(date); dismiss() }.keyboardShortcut(.defaultAction).disabled(date < .now)
            }
        }
        .padding(20)
        .fixedSize()
    }
}
