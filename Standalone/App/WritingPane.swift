import MailCore
import SwiftUI

/// Settings: undo send, a signature for each account, and templates.
struct WritingPane: View {
    @Environment(AppModel.self) private var model
    @AppStorage("undoSendDelay") private var delay = 10
    @State private var selection: Item?
    enum Item: Hashable { case signature(String), template(UUID) }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("Undo send", selection: $delay) {
                    Text("Off").tag(0)
                    ForEach([5, 10, 20, 30], id: \.self) { Text("\($0) seconds").tag($0) }
                }.fixedSize()
                Text("Messages are held back this long before they go out.").font(.caption).foregroundStyle(.secondary)
                Spacer()
            }.padding(10)
            Divider()
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    List(selection: $selection) {
                        Section("Signatures") { ForEach(model.accounts) { Text($0.label).tag(Item.signature($0.id)) } }
                        Section("Templates") {
                            ForEach(model.writing.templates) { Text($0.name.isEmpty ? "Untitled" : $0.name).tag(Item.template($0.id)) }
                        }
                    }
                    Divider()
                    HStack {
                        Button("Add Template") {
                            let t = WritingSettings.Template(name: "New Template")
                            model.writing.templates.append(t)
                            selection = .template(t.id)
                        }
                        Spacer()
                        if case .template(let id) = selection {
                            Button { selection = nil; model.writing.templates.removeAll { $0.id == id } } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.plain).help("Remove template").accessibilityLabel("Remove template")
                        }
                    }.padding(10)
                }.frame(width: 200)
                Divider()
                editor.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear { if selection == nil { selection = model.accounts.first.map { .signature($0.id) } } }
    }

    @ViewBuilder private var editor: some View {
        @Bindable var model = model
        switch selection {
        case .signature(let id):
            StoredTextEditor(html: Binding(get: { model.signature(id) }, set: { model.writing.signatures[id] = $0.isEmpty ? nil : $0 }), label: "Signature")
                .id(id)
        case .template(let id):
            // By id, not by position: a template can be removed while its editor is still on screen.
            let t = Binding(get: { model.writing.templates.first { $0.id == id } ?? .init(name: "") },
                            set: { new in if let i = model.writing.templates.firstIndex(where: { $0.id == id }) { model.writing.templates[i] = new } })
            VStack(spacing: 0) {
                Form {
                    TextField("Name", text: t.name)
                    TextField("Subject", text: t.subject)
                }.padding(10)
                Divider()
                StoredTextEditor(html: t.html, label: "Template")
            }.id(id)
        case nil:
            Text("Choose a signature or template").foregroundStyle(.secondary)
        }
    }
}

/// Edits text that is kept as HTML.
private struct StoredTextEditor: View {
    @Binding var html: String
    let label: String
    @State private var text: NSAttributedString
    @State private var controller = EditorController()

    init(html: Binding<String>, label: String) {
        _html = html
        self.label = label
        _text = State(initialValue: RichText.attributed(html: html.wrappedValue))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack { FormatButtons(controller: controller); Spacer() }.padding(.horizontal, 10).padding(.vertical, 3)
            HLine()
            RichTextEditor(text: $text, controller: controller, label: label).background(Style.content)
        }
        .linkPrompt(controller)
        .onChange(of: text) { html = RichText.html(text) }
    }
}
