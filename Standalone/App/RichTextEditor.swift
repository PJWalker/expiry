import AppKit
import MailCore
import SwiftUI

/// Connects the formatting buttons to the text view they belong to.
@MainActor @Observable
final class EditorController {
    @ObservationIgnored fileprivate(set) weak var view: NSTextView?
    fileprivate(set) var state = RichTextEditing.State()
    var asksForLink = false

    func perform(_ action: (NSTextView) -> Void) {
        guard let view else { return }
        focus()
        action(view)
        refresh()
    }

    func focus() { if let view { view.window?.makeFirstResponder(view) } }

    fileprivate func refresh() {
        guard let view else { return }
        let new = RichTextEditing.state(view)
        if new != state { state = new }
    }
}

/// AppKit's text view, because SwiftUI's editor has no lists or links.
struct RichTextEditor: NSViewRepresentable {
    @Binding var text: NSAttributedString
    let controller: EditorController
    var label = "Message"
    /// Takes the keyboard when it appears, with the insertion point at the start.
    var startsFocused = false
    /// Gets files that are dropped or pasted.
    var attach: (([URL]) -> Void)?

    final class TextView: NSTextView {
        var attach: (([URL]) -> Void)?
        var startsFocused = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard startsFocused, window != nil else { return }
            startsFocused = false
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                window?.makeFirstResponder(self)
                setSelectedRange(NSRange(location: 0, length: 0))
            }
        }

        private func files(_ p: NSPasteboard) -> [URL] {
            attach == nil ? [] : p.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        }

        /// Formatting comes along, but not the other app's fonts and colours.
        override func paste(_ sender: Any?) {
            let p = NSPasteboard.general, files = files(p)
            if !files.isEmpty { attach?(files); return }
            if let html = p.string(forType: .html) {
                // Not the system's reader, which would load the page's pictures.
                RichTextEditing.insert(RichText.attributed(html: html, keepsLook: false), in: self)
            } else if let rtf = p.data(forType: .rtf), let s = NSAttributedString(rtf: rtf, documentAttributes: nil) {
                RichTextEditing.insert(RichText.cleaned(s), in: self)
            } else if p.string(forType: .string) != nil {
                pasteAsPlainText(sender)
            } else if let attach, let image = NSImage(pasteboard: p), let tiff = image.tiffRepresentation,
                      let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                let file = folder.appendingPathComponent("Pasted Image.png")
                defer { try? FileManager.default.removeItem(at: folder) }
                guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil,
                      (try? png.write(to: file)) != nil else { return NSSound.beep() }
                attach([file])
            }
        }

        override var acceptableDragTypes: [NSPasteboard.PasteboardType] { super.acceptableDragTypes + (attach == nil ? [] : [.fileURL]) }
        override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
            files(sender.draggingPasteboard).isEmpty ? super.draggingEntered(sender) : .copy
        }
        override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
            files(sender.draggingPasteboard).isEmpty ? super.draggingUpdated(sender) : .copy
        }
        override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
            let files = files(sender.draggingPasteboard)
            guard !files.isEmpty else { return super.performDragOperation(sender) }
            attach?(files)
            return true
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: RichTextEditor
        /// What the view and the binding last agreed on.
        var shown: NSAttributedString?
        /// The text view doesn't keep its storage alive.
        let storage = NSTextStorage()
        init(_ parent: RichTextEditor) { self.parent = parent }

        func textDidChange(_ n: Notification) {
            let copy = NSAttributedString(attributedString: storage)
            shown = copy
            parent.text = copy
            refresh()
        }
        func textViewDidChangeSelection(_ n: Notification) { refresh() }
        func textView(_ v: NSTextView, shouldChangeTypingAttributes old: [String: Any], toAttributes new: [NSAttributedString.Key: Any]) -> [NSAttributedString.Key: Any] {
            RichText.typing(new)
        }
        /// Not at once: this can be called while SwiftUI is updating its views.
        private func refresh() { DispatchQueue.main.async { [weak self] in self?.parent.controller.refresh() } }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        // The older text system, whose lists keep their bullets in the text, where RichText expects them.
        let layout = NSLayoutManager(), box = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        box.widthTracksTextView = true
        context.coordinator.storage.addLayoutManager(layout)
        layout.addTextContainer(box)
        let v = TextView(frame: .zero, textContainer: box)
        v.minSize = .zero
        v.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        v.isVerticallyResizable = true
        v.autoresizingMask = [.width]
        v.textContainerInset = NSSize(width: 9, height: 8)
        v.drawsBackground = false
        v.isRichText = true
        v.importsGraphics = false
        v.allowsUndo = true
        v.usesFontPanel = true
        v.isContinuousSpellCheckingEnabled = true
        v.typingAttributes = RichText.base
        v.startsFocused = startsFocused
        v.setAccessibilityLabel(label)
        v.delegate = context.coordinator
        controller.view = v
        let scroll = NSScrollView()
        scroll.documentView = v
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let c = context.coordinator
        c.parent = self
        guard let v = scroll.documentView as? TextView else { return }
        v.attach = attach
        if c.shown !== text {
            c.shown = text
            c.storage.setAttributedString(text)
            v.setSelectedRange(NSRange(location: 0, length: 0))
        }
    }
}

/// The formatting buttons: in a message's toolbar, and above the text in Settings.
/// The view with the text needs `linkPrompt` as well.
struct FormatButtons: View {
    let controller: EditorController

    var body: some View {
        let s = controller.state
        HStack(spacing: 1) {
            button("Bold", "bold", s.bold) { RichTextEditing.toggleBold($0) }
            button("Italic", "italic", s.italic) { RichTextEditing.toggleItalic($0) }
            button("Underline", "underline", s.underline) { RichTextEditing.toggleUnderline($0) }
            button("Strikethrough", "strikethrough", s.strike) { RichTextEditing.toggleStrike($0) }
            VLine()
            button("Bulleted List", "list.bullet", s.bullets) { RichTextEditing.toggleList($0, numbered: false) }
            button("Numbered List", "list.number", s.numbers) { RichTextEditing.toggleList($0, numbered: true) }
            VLine()
            Button { controller.asksForLink = true } label: { Label("Link", systemImage: "link") }
                .keyboardShortcut("k").help("Add or change a link").accessibilityLabel("Link")
                .background(s.link == nil ? .clear : Style.on, in: .rect(cornerRadius: Style.radius))
            button("Remove Formatting", "eraser", false) { RichTextEditing.clear($0) }
        }
        .buttonStyle(FlatButtonStyle())
        .accessibilityElement(children: .contain)
    }

    private func button(_ title: String, _ icon: String, _ isOn: Bool, _ action: @escaping (NSTextView) -> Void) -> some View {
        Button { controller.perform(action) } label: { Label(title, systemImage: icon) }
            .background(isOn ? Style.on : .clear, in: .rect(cornerRadius: Style.radius))
            .help(title).accessibilityLabel(title).accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private struct VLine: View {
        var body: some View { Rectangle().fill(Style.line).frame(width: 1, height: 14).padding(.horizontal, 5) }
    }
}

extension View {
    /// Asks where a link should lead. On the content, because alerts don't belong to a toolbar.
    func linkPrompt(_ controller: EditorController) -> some View { modifier(LinkPrompt(controller: controller)) }
}

private struct LinkPrompt: ViewModifier {
    @Bindable var controller: EditorController
    @State private var link = ""
    @State private var isBadLink = false

    func body(content: Content) -> some View {
        content
            .onChange(of: controller.asksForLink) { if controller.asksForLink { link = controller.state.link ?? "" } }
            .alert("Link", isPresented: $controller.asksForLink) {
                TextField("example.com", text: $link)
                Button("OK") { controller.perform { isBadLink = !RichTextEditing.setLink($0, link) } }
                Button("Cancel", role: .cancel) {}
            } message: { Text("Leave it empty to remove the link.") }
            .alert("That isn't a web or email address.", isPresented: $isBadLink) { Button("OK", role: .cancel) {} }
    }
}
