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

/// Turns off the list's own selection drawing and row gaps, so rows can draw the flat one.
struct FlatTable: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ marker: NSView, context: Context) {
        DispatchQueue.main.async { [weak marker] in
            var parent = marker?.superview
            while let p = parent {
                if let table = first(NSTableView.self, in: p) {
                    table.selectionHighlightStyle = .none
                    table.intercellSpacing = .zero
                    table.sizeLastColumnToFit()   // it left room for the gap
                    return
                }
                parent = p.superview
            }
        }
    }
}

private func first<T: NSView>(_ type: T.Type, in view: NSView, where matches: (T) -> Bool = { _ in true }) -> T? {
    if let v = view as? T, matches(v) { return v }
    for s in view.subviews { if let v = first(type, in: s, where: matches) { return v } }
    return nil
}

/// The pale rounded field in the middle of the toolbar.
struct SearchField: View {
    @Environment(AppModel.self) private var model
    @FocusState private var isFocused: Bool

    var body: some View {
        @Bindable var model = model
        HStack(spacing: 4) {
            Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(.secondary).frame(width: 16)
            TextField("Search \(model.placeTitle)", text: $model.search)
                .textFieldStyle(.plain).font(.system(size: 13)).focused($isFocused)
                .onSubmit { Task { await model.searchServer() } }
                .onExitCommand { model.search = ""; isFocused = false }
            if !model.search.isEmpty {
                Button { model.search = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 12)) }
                    .buttonStyle(.plain).foregroundStyle(.tertiary).accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 5)
        .frame(minWidth: 120, idealWidth: 280, maxWidth: 320, minHeight: 24, maxHeight: 24)
        .background(isFocused ? .clear : Style.hover, in: .rect(cornerRadius: Style.radius))
        // Opaque, because the line between the columns runs behind it.
        .background(Style.content, in: .rect(cornerRadius: Style.radius))
        .overlay { RoundedRectangle(cornerRadius: Style.radius).strokeBorder(Color.accentColor, lineWidth: isFocused ? 2 : 0) }
        .onChange(of: model.searchRequests) {
            // SwiftUI can't move the keyboard into the toolbar: setting isFocused does nothing.
            guard let window = NSApp.keyWindow, let frame = window.contentView?.superview else { return }
            window.makeFirstResponder(first(NSTextField.self, in: frame, where: \.isEditable))
        }
    }
}
