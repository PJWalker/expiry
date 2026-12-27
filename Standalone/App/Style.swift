import AppKit
import SwiftUI

/// The flat, compact look shared with FinderPlus: opaque panes, hairlines, no glass.
enum Style {
    static let radius: CGFloat = 5
    static let sidebarRow: CGFloat = 24
    static let statusBar: CGFloat = 24

    static let sidebar = Color(nsColor: NSColor(name: nil) {
        $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(white: 0.16, alpha: 1) : NSColor(white: 0.945, alpha: 1)
    })
    static let content = Color(nsColor: .controlBackgroundColor)
    static let line = Color(nsColor: .separatorColor)
    static let hover = Color(nsColor: .quaternarySystemFill)
    static let pressed = Color(nsColor: .tertiarySystemFill)
    static let on = Color(nsColor: .secondarySystemFill)
    static let selection = Color(nsColor: .selectedContentBackgroundColor)
    static let quietSelection = Color(nsColor: .unemphasizedSelectedContentBackgroundColor)
}

/// A borderless icon that gets a fill only under the pointer.
struct FlatButtonStyle: ButtonStyle {
    var width: CGFloat = 28
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(.iconOnly)
            .font(.system(size: 13))
            .foregroundStyle(.primary)
            .opacity(isEnabled ? 0.75 : 0.3)
            .frame(width: width, height: 24)
            .background(configuration.isPressed ? Style.pressed : isHovered && isEnabled ? Style.hover : .clear, in: .rect(cornerRadius: Style.radius))
            .contentShape(.rect)
            .onHover { isHovered = $0 }
    }
}

/// An icon with a small arrow that opens a menu.
struct FlatMenu<Content: View>: View {
    let title: String
    let icon: String
    @ViewBuilder let content: Content

    var body: some View {
        Menu { content } label: {
            HStack(spacing: 4) {
                Image(systemName: icon).frame(width: 18)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(FlatButtonStyle(width: 38))
        .fixedSize()
        .help(title)
    }
}

struct HLine: View {
    var body: some View { Style.line.frame(height: 1) }
}

/// A hairline between two columns that can be dragged to resize the one before it.
struct ColumnDivider: View {
    @Binding var width: Double
    let range: ClosedRange<Double>
    @State private var start: Double?

    var body: some View {
        Style.line.frame(width: 1)
            .overlay {
                Color.clear.frame(width: 7).contentShape(.rect)
                    .pointerStyle(.columnResize)
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                        .onChanged { g in
                            let from = start ?? width
                            start = from
                            width = min(max(from + g.translation.width, range.lowerBound), range.upperBound)
                        }
                        .onEnded { _ in start = nil })
            }
            .zIndex(1)
    }
}

/// A plain strip behind the toolbar's buttons, because a scrolling column runs on underneath them.
struct UnderToolbar: ViewModifier {
    let height: CGFloat
    let color: Color

    func body(content: Content) -> some View {
        content.overlay(alignment: .top) { color.frame(height: height).allowsHitTesting(false) }
    }
}

/// Turns off the list's own selection drawing and row gaps, so rows can draw the flat one.
/// Also keeps the selected row in view: SwiftUI's scrollTo goes by guessed heights and can stop short.
struct FlatTable: NSViewRepresentable {
    let selection: Set<String>

    final class Coordinator { var shown: Set<String>? }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ marker: NSView, context: Context) {
        // Only for a new selection: arriving mail also updates the list, and mustn't scroll it back.
        let isNew = context.coordinator.shown != selection
        context.coordinator.shown = selection
        DispatchQueue.main.async { [weak marker] in
            var parent = marker?.superview
            while let p = parent {
                if let table = first(NSTableView.self, in: p) {
                    table.selectionHighlightStyle = .none
                    table.intercellSpacing = .zero
                    table.sizeLastColumnToFit()   // it left room for the gap
                    if isNew, table.numberOfSelectedRows == 1 {
                        table.scrollRowToVisible(table.selectedRow)
                        table.layoutSubtreeIfNeeded()   // now the row has its real height
                        table.scrollRowToVisible(table.selectedRow)
                    }
                    return
                }
                parent = p.superview
            }
        }
    }
}

private func first<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
    if let v = view as? T { return v }
    for s in view.subviews { if let v = first(type, in: s) { return v } }
    return nil
}

/// The pale rounded field in the middle of the toolbar.
struct SearchField: View {
    @Environment(AppModel.self) private var model
    @State private var isFocused = false

    var body: some View {
        @Bindable var model = model
        HStack(spacing: 4) {
            Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(.secondary).frame(width: 16)
            PlainTextField(prompt: "Search \(model.placeTitle)", text: $model.search, isFocused: $isFocused, focusRequests: model.searchRequests) {
                Task { await model.searchServer() }
            }
            if !model.search.isEmpty {
                Button { model.search = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 12)) }
                    .buttonStyle(.plain).foregroundStyle(.tertiary).accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 5)
        .frame(minWidth: 120, idealWidth: 280, maxWidth: 320, minHeight: 24, maxHeight: 24)
        .background(isFocused ? Style.content : Style.hover, in: .rect(cornerRadius: Style.radius))
        .overlay { RoundedRectangle(cornerRadius: Style.radius).strokeBorder(Color.accentColor, lineWidth: isFocused ? 2 : 0) }
    }
}

/// An AppKit text field, because SwiftUI's focus state doesn't work inside a toolbar.
private struct PlainTextField: NSViewRepresentable {
    let prompt: String
    @Binding var text: String
    @Binding var isFocused: Bool
    let focusRequests: Int
    let submit: () -> Void

    final class Field: NSTextField {
        var focused: () -> Void = {}
        override func becomeFirstResponder() -> Bool {
            let ok = super.becomeFirstResponder()
            if ok { focused() }
            return ok
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: PlainTextField
        var requests: Int
        init(_ parent: PlainTextField) { self.parent = parent; requests = parent.focusRequests }

        func controlTextDidChange(_ n: Notification) {
            if let f = n.object as? NSTextField { parent.text = f.stringValue }
        }
        func controlTextDidEndEditing(_ n: Notification) { parent.isFocused = false }
        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            switch command {
            case #selector(NSResponder.cancelOperation(_:)):
                parent.text = ""
                // Back to the message list, so the arrow keys work.
                control.window?.makeFirstResponder(control.window?.contentView.flatMap { first(NSTableView.self, in: $0) })
            case #selector(NSResponder.insertNewline(_:)):
                parent.submit()
            default: return false
            }
            return true
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> Field {
        let f = Field()
        f.isBordered = false
        f.drawsBackground = false
        f.focusRingType = .none
        f.font = .systemFont(ofSize: 13)
        f.lineBreakMode = .byTruncatingTail
        f.cell?.isScrollable = true
        f.setContentHuggingPriority(.defaultLow, for: .horizontal)
        f.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        f.delegate = context.coordinator
        let coordinator = context.coordinator
        f.focused = { DispatchQueue.main.async { coordinator.parent.isFocused = true } }
        return f
    }

    func updateNSView(_ f: Field, context: Context) {
        context.coordinator.parent = self
        if f.stringValue != text { f.stringValue = text }
        f.placeholderString = prompt
        f.setAccessibilityLabel(prompt)
        guard context.coordinator.requests != focusRequests else { return }
        context.coordinator.requests = focusRequests
        DispatchQueue.main.async { [weak f] in f?.window?.makeFirstResponder(f) }
    }
}
