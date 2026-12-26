import MailCore
import SwiftUI
import UniformTypeIdentifiers

struct ComposeView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let id: UUID?
    @State private var draft: ComposeDraft?
    @State private var original: ComposeDraft?
    @State private var showsBcc = false
    @State private var isSending = false
    @State private var isSent = false
    @State private var isClosed = false
    @State private var problem: String?
    @State private var picksFiles = false
    @State private var cursor: TextSelection?
    @FocusState private var focus: Field?
    enum Field { case to, cc, bcc, subject, body }

    var body: some View {
        Group {
            if draft != nil { editor } else { Color.clear }
        }
        .onAppear {
            guard draft == nil else { return }
            guard let id, let d = model.draft(id) else { dismiss(); return }
            draft = d
            original = d
            showsBcc = !d.bcc.isEmpty
            // Above the quoted text, as in Mail.
            cursor = TextSelection(insertionPoint: d.message.body.startIndex)
            focus = d.to.isEmpty ? .to : .body
        }
        .onChange(of: hasChanges) { if let draft { model.setUnsent(draft.id, hasChanges) } }
        .onDisappear {
            isClosed = true
            // While sending, the outcome decides: see send().
            guard !isSent, !isSending, let draft, hasChanges else { return }
            Task { await model.keep(draft) }
        }
    }

    private var hasChanges: Bool {
        guard let d = draft, let o = original else { return false }
        return d.needsSaving || d.message != o.message || d.to != o.to || d.cc != o.cc || d.bcc != o.bcc
    }

    private var editor: some View {
        let d = Binding(get: { draft! }, set: { draft = $0 })
        return VStack(spacing: 0) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 0) {
                line("To:", d.to, .to)
                line("Cc:", d.cc, .cc)
                if showsBcc { line("Bcc:", d.bcc, .bcc) }
                line("Subject:", d.message.subject, .subject)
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
            TextEditor(text: d.message.body, selection: $cursor)
                .font(.system(size: 13)).focused($focus, equals: .body)
                .scrollContentBackground(.hidden).padding(.horizontal, 10).padding(.top, 8)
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
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                HStack(spacing: 1) {
                    if isSending { ProgressView().controlSize(.small).padding(.trailing, 6) }
                    Button { showsBcc.toggle() } label: { Label("Bcc", systemImage: "eye.slash") }.help("Show or hide Bcc").accessibilityLabel("Show or hide Bcc")
                    Button { picksFiles = true } label: { Label("Attach", systemImage: "paperclip") }
                        .keyboardShortcut("a", modifiers: [.command, .shift]).help("Attach files").accessibilityLabel("Attach files")
                    Button { Task { await send() } } label: { Label("Send", systemImage: "paperplane") }
                        .keyboardShortcut("d", modifiers: [.command, .shift]).help("Send").accessibilityLabel("Send")
                        .disabled(isSending || (d.wrappedValue.to + d.wrappedValue.cc + d.wrappedValue.bcc).trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .buttonStyle(FlatButtonStyle())
                .accessibilityElement(children: .contain)
            }
            .sharedBackgroundVisibility(.hidden)
        }
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .disabled(isSending)
        .fileImporter(isPresented: $picksFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { attach(urls) }
        }
        .dropDestination(for: URL.self) { urls, _ in attach(urls.filter(\.isFileURL)); return true }
        .alert("The message wasn't sent", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(problem ?? "") }
    }

    @ViewBuilder private func line(_ title: String, _ text: Binding<String>, _ field: Field) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            TextField("", text: text).textFieldStyle(.plain).focused($focus, equals: field)
        }.font(.system(size: 13)).padding(.vertical, 4)
        HLine()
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

    private func send() async {
        guard let draft else { return }
        let bad = [draft.to, draft.cc, draft.bcc].flatMap(Address.parseList).filter { !$0.isValid }
        guard bad.isEmpty else { problem = "“\(bad[0].email)” isn't a valid address."; return }
        isSending = true
        defer { isSending = false }
        do {
            try await model.send(draft)
            isSent = true
            dismiss()
        } catch {
            problem = error.localizedDescription
            if isClosed { await model.keep(draft) }
        }
    }
}
