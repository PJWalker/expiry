import AppKit
import MailCore
import SwiftUI

/// Connects the formatting buttons to the text view they belong to.
@MainActor @Observable
final class EditorController {
    @ObservationIgnored fileprivate(set) weak var view: NSTextView?
    fileprivate(set) var state = RichTextEditing.State()

    func perform(_ action: (NSTextView) -> Void) {
        guard let view else { return }
        focus()
        action(view)
        refresh()
    }

    @ObservationIgnored private var linkPopover: NSPopover?

    /// Asks where a link should lead, in a popover that points at the text it is for.
    func editLink() {
        if let p = linkPopover, p.isShown { return p.close() }
        guard let view, let window = view.window else { return }
        let (range, link) = RichTextEditing.linkTarget(view)
        view.scrollRangeToVisible(range)
        var rect: NSRect
        if range.length > 0, let layout = view.layoutManager, let box = view.textContainer {
            // All selected lines that are in view, so the popover doesn't cover any.
            rect = layout.boundingRect(forGlyphRange: layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil), in: box)
                .offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y).intersection(view.visibleRect)
        } else {
            rect = view.convert(window.convertFromScreen(view.firstRect(forCharacterRange: range, actualRange: nil)), from: nil)
        }
        rect.size.width = max(rect.width, 1)
        rect.size.height = max(rect.height, 1)
        let p = NSPopover()
        p.behavior = .transient
        let host = NSHostingController(rootView: LinkEditor(controller: self, link: link ?? "", hasLink: link != nil) { [weak p] in p?.close() })
        host.sizingOptions = .preferredContentSize
        p.contentViewController = host
        linkPopover = p
        p.show(relativeTo: rect, of: view, preferredEdge: .maxY)   // below: the text view counts downwards
        host.view.window?.makeKey()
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
    /// Read once, when the view appears. After that only the view changes it: an update can still carry
    /// an older text, and setting that would undo typing and move the insertion point.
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
        /// The text view doesn't keep its storage alive.
        let storage = NSTextStorage()
        init(_ parent: RichTextEditor) { self.parent = parent }

        func textDidChange(_ n: Notification) {
            parent.text = NSAttributedString(attributedString: storage)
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
        context.coordinator.storage.setAttributedString(text)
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
        context.coordinator.parent = self
        guard let v = scroll.documentView as? TextView else { return }
        v.attach = attach
    }
}

/// The formatting buttons: in a message's toolbar, and above the text in Settings.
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
            Button { controller.editLink() } label: { Label("Link", systemImage: "link") }
                .keyboardShortcut("k").help("Add or change a link").accessibilityLabel("Link")
                .accessibilityAddTraits(s.link == nil ? [] : .isSelected)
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

/// Where a link leads. Return sets it, Escape closes it.
private struct LinkEditor: View {
    let controller: EditorController
    @State var link: String
    let hasLink: Bool
    let close: () -> Void
    @State private var isBad = false
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                TextField("Link", text: $link, prompt: Text("example.com")).labelsHidden().textFieldStyle(.roundedBorder).frame(width: 240)
                    .focused($isFocused).onSubmit { set(link) }
                Button(hasLink ? "Change" : "Add") { set(link) }.disabled(link.trimmingCharacters(in: .whitespaces).isEmpty)
                if hasLink { Button("Remove") { set("") } }
            }
            if isBad { Text("That isn't a web or email address.").font(.system(size: 11)).foregroundStyle(.red) }
        }
        .padding(12)
        .onAppear { isFocused = true }
        .onExitCommand(perform: close)
        .onChange(of: link) { isBad = false }
    }

    private func set(_ address: String) {
        var isSet = false
        controller.perform { isSet = RichTextEditing.setLink($0, address) }
        if isSet { close() } else { isBad = true; isFocused = true }
    }
}
