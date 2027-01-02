import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI

/// The flat, compact look shared with FinderPlus: opaque panes, hairlines, no glass.
enum Style {
    static let radius: CGFloat = 5
    static let sidebarRow: CGFloat = 24

    static let sidebar = Color(nsColor: NSColor(name: nil) {
        $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(white: 0.16, alpha: 1) : NSColor(white: 0.945, alpha: 1)
    })
    static let content = Color(nsColor: .controlBackgroundColor)
    static let line = Color(nsColor: .separatorColor)
    /// The line between columns. Opaque, as it runs over the sidebar's grey, white and blurred mail and must look the same on all.
    static let columnLine = NSColor(name: nil) { appearance in
        var color = NSColor.separatorColor
        appearance.performAsCurrentDrawingAppearance {
            if let line = NSColor.separatorColor.usingColorSpace(.sRGB), let page = NSColor.controlBackgroundColor.usingColorSpace(.sRGB) {
                color = page.blended(withFraction: line.alphaComponent, of: line.withAlphaComponent(1)) ?? color
            }
        }
        return color
    }
    static let hover = Color(nsColor: .quaternarySystemFill)
    static let pressed = Color(nsColor: .tertiarySystemFill)
    static let on = Color(nsColor: .secondarySystemFill)
    static let selection = Color(nsColor: .selectedContentBackgroundColor)
    static let quietSelection = Color(nsColor: .unemphasizedSelectedContentBackgroundColor)
}

/// A borderless icon that gets a fill only under the pointer, and fades when its window is inactive.
struct FlatButtonStyle: ButtonStyle {
    var width: CGFloat = 28
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.appearsActive) private var isActive
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(.iconOnly)
            .font(.system(size: 13))
            .foregroundStyle(.primary)
            .opacity((isEnabled ? 0.75 : 0.3) * (isActive ? 1 : 0.5))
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
            // A real label, so VoiceOver can name it.
            Label(title, systemImage: icon).labelStyle(IconAndArrow())
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(FlatButtonStyle(width: 38))
        .fixedSize()
        .help(title)
        // With this look, VoiceOver can't find the menu, and a stand-in for it doesn't open. So it gets the choices themselves.
        .accessibilityRepresentation { VStack { content }.accessibilityElement(children: .contain).accessibilityLabel(title) }
    }
}

private struct IconAndArrow: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon.frame(width: 18)
            Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).accessibilityHidden(true)
        }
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
        Color(nsColor: Style.columnLine).frame(width: 1)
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

/// Where the toolbar has something in it, from left to right.
@MainActor @Observable
final class ToolbarItems {
    /// Where they are in the window.
    var frames: [ClosedRange<CGFloat>] = []
    /// Where the window's close, minimise and zoom buttons end.
    var windowButtons: CGFloat = 0

    /// Over this distance the blur and fade beside an item go from nothing to full.
    static let feather: CGFloat = 16

    /// Items close together share one stretch, so there are no slivers of sharp mail between them.
    func spans(width: CGFloat) -> [ClosedRange<CGFloat>] {
        var result: [ClosedRange<CGFloat>] = []
        let all = (windowButtons > 0 ? [0...windowButtons] : []) + frames
        for f in all.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            var low = (f.lowerBound - Self.feather - 2).rounded(.down), high = (f.upperBound + Self.feather + 2).rounded(.up)
            // Nothing is left to see beside an item at the window's edge.
            if low < Self.feather { low = 0 }
            if high > width - Self.feather { high = width }
            guard low < high else { continue }
            if let last = result.last, low <= last.upperBound + 8 {
                result[result.count - 1] = last.lowerBound...max(last.upperBound, high)
            } else { result.append(low...high) }
        }
        return result
    }
}

/// A column scrolls on under the toolbar, where it fades into its own colour. `ToolbarBlur` blurs it as well.
/// Both happen only around the toolbar's items. The rest of it is clear.
/// The system's own scroll edge effect needs the toolbar's background, which brings a hard line and a tint.
struct ToolbarFade: ViewModifier {
    let height: CGFloat
    let color: Color
    let width: CGFloat
    let items: ToolbarItems

    func body(content: Content) -> some View {
        content.overlay(alignment: .top) {
            LinearGradient(colors: [color.opacity(0.9), color.opacity(0.65), color.opacity(0)], startPoint: .top, endPoint: .bottom)
                .mask { Mask(width: width, items: items) }
                .frame(height: height).offset(y: -height)
                .allowsHitTesting(false)
        }
    }

    /// A view of its own, so that only this is drawn again when items move, and not the column.
    private struct Mask: View {
        let width: CGFloat
        let items: ToolbarItems

        var body: some View {
            GeometryReader { g in
                let x = g.frame(in: .global).minX
                ForEach(Array(items.spans(width: width).enumerated()), id: \.offset) { _, s in
                    HStack(spacing: 0) {
                        if s.lowerBound > 0 { edge(.leading, .trailing) }
                        Color.black
                        if s.upperBound < width { edge(.trailing, .leading) }
                    }
                    .frame(width: s.upperBound - s.lowerBound).offset(x: s.lowerBound - x)
                }
            }
        }

        private func edge(_ from: UnitPoint, _ to: UnitPoint) -> some View {
            LinearGradient(colors: [.clear, .black], startPoint: from, endPoint: to).frame(width: ToolbarItems.feather)
        }
    }
}

/// Blurs the top of the window's content, more and more towards the edge: each layer reaches less far down,
/// and blurs what the ones below it already blurred. It ends where the toolbar does, so mail at rest stays sharp.
struct ToolbarBlur: View {
    let height: CGFloat
    let width: CGFloat
    /// Where the lines between the columns are. They stay sharp up to the top.
    let lines: [CGFloat]
    let items: ToolbarItems

    var body: some View { BlurLayers(height: height, lines: lines, spans: items.spans(width: width), items: items) }
}

private struct BlurLayers: NSViewRepresentable {
    let height: CGFloat
    let lines: [CGFloat]
    /// Which parts of the toolbar to blur behind.
    let spans: [ClosedRange<CGFloat>]
    let items: ToolbarItems

    /// A layer blurs only what lies beside it in the same view, so these go next to the window's content, under the toolbar.
    final class Marker: NSView {
        var height: CGFloat = 0 { didSet { if height != oldValue { arrange() } } }
        var lines: [CGFloat] = [] { didSet { if lines != oldValue { arrange() } } }
        var spans: [ClosedRange<CGFloat>] = [] {
            didSet {
                if spans != oldValue { arrange() }
            }
        }
        var items: ToolbarItems?
        private let dividers = [Divider(), Divider()]
        private var observers: [NSObjectProtocol] = []
        /// The toolbar's items and the views around them.
        private var watched: Set<ObjectIdentifier> = []
        private var isMeasuring = false
        /// Together they blur by about 5 points at the top. Every layer slows down resizing, even a hidden one,
        /// and there can be a few stretches, so there are only as many as it takes to look smooth.
        private static let radii = [0.8, 1.8, 2.9, 4.0]
        /// One stack of layers for each span.
        private var stacks: [[NSView]] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            build()
            watched = []
            measureSoon()
            // Mail under the window's own buttons needs blurring too.
            guard let button = window?.standardWindowButton(.zoomButton) else { return }
            let end = button.convert(button.bounds, to: nil).maxX
            DispatchQueue.main.async { [items] in items?.windowButtons = end }
        }

        /// Resizing moves many items at once, so this waits until they all have. One view measures them all:
        /// with one in every item, resizing took twice as long.
        func measureSoon() {
            guard !isMeasuring else { return }
            isMeasuring = true
            DispatchQueue.main.async { [weak self] in
                self?.isMeasuring = false
                self?.measure()
            }
        }

        private func measure() {
            guard let window, let toolbar = window.toolbar, let items else { return }
            // Without those that don't fit any more and went into the overflow menu.
            let shown = (toolbar.visibleItems ?? toolbar.items).compactMap(\.view).filter { firstView(NothingToBlur.Mark.self, in: $0) == nil }
            let frames = shown.filter { $0.window != nil }.map { v in
                let r = v.convert(v.bounds, to: nil)
                return r.minX...r.maxX
            }.sorted { $0.lowerBound < $1.lowerBound }
            if frames != items.frames { items.frames = frames }
            watch(toolbar.items.compactMap(\.view), of: toolbar, in: window)
        }

        private func watch(_ views: [NSView], of toolbar: NSToolbar, in window: NSWindow) {
            var all: [ObjectIdentifier: NSView] = [:]
            for v in views {
                var next: NSView? = v
                while let n = next, all.updateValue(n, forKey: ObjectIdentifier(n)) == nil { next = n.superview }
            }
            guard watched != Set(all.keys) else { return }
            watched = Set(all.keys)
            observers.forEach(NotificationCenter.default.removeObserver)
            all.values.forEach { $0.postsFrameChangedNotifications = true }
            // A window update only follows an event, so it isn't enough.
            let sources: [(Notification.Name, AnyObject)] = all.values.map { (NSView.frameDidChangeNotification, $0) }
                + [(NSWindow.didUpdateNotification, window), (NSToolbar.willAddItemNotification, toolbar), (NSToolbar.didRemoveItemNotification, toolbar)]
            observers = sources.map { name, object in
                NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.measureSoon() }
                }
            }
        }

        private func build() {
            (stacks.joined() + dividers).forEach { $0.removeFromSuperview() }
            stacks = []
            guard let content = window?.contentView, let frame = content.superview else { return }
            for d in dividers { frame.addSubview(d, positioned: .above, relativeTo: content) }
            arrange()
        }

        /// The others stay, or they would flicker.
        private func addOrRemoveStacks(in frame: NSView, above content: NSView) {
            while stacks.count > spans.count { stacks.removeLast().forEach { $0.removeFromSuperview() } }
            while stacks.count < spans.count {
                let new = Self.radii.map { Layer(radius: $0) }
                var below = stacks.last?.last ?? content
                for l in new { frame.addSubview(l, positioned: .above, relativeTo: below); below = l }
                stacks.append(new)
            }
        }

        private func arrange() {
            guard let content = window?.contentView, let frame = content.superview else { return }
            addOrRemoveStacks(in: frame, above: content)
            let end = lines.last ?? content.frame.width   // the messages beside the list stay sharp
            for (span, layers) in zip(spans, stacks) {
                for (i, l) in layers.enumerated() {
                    let part = CGFloat(i) / CGFloat(layers.count), h = height * (1 - CGFloat(i) / CGFloat(layers.count + 1))
                    // Weaker at the sides too, except at the window's edges.
                    let left = span.lowerBound > 0 ? span.lowerBound + part * ToolbarItems.feather : 0
                    let right = span.upperBound < end ? span.upperBound - part * ToolbarItems.feather : end
                    l.frame = NSRect(x: content.frame.minX + left, y: content.frame.maxY - h, width: max(0, right - left), height: h)
                    l.autoresizingMask = [.minYMargin]
                }
            }
            for (d, x) in zip(dividers, lines) {
                d.frame = NSRect(x: content.frame.minX + x, y: content.frame.maxY - height, width: 1, height: height)
                d.autoresizingMask = [.minYMargin]
            }
        }
    }

    final class Divider: NSView {
        override func draw(_ dirtyRect: NSRect) { Style.columnLine.setFill(); bounds.fill() }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    /// In steps too small to see, because a layer with a gradient mask doesn't blur at all.
    final class Layer: NSView {
        init(radius: Double) {
            super.init(frame: .zero)
            wantsLayer = true
            layerUsesCoreImageFilters = true
            let blur = CIFilter.gaussianBlur()
            blur.radius = Float(radius)
            // Near the window's edges the blur takes in the nothing outside, which would make the window see-through there.
            let opaque = CIFilter.colorMatrix()
            opaque.aVector = CIVector(x: 0, y: 0, z: 0, w: 0)
            opaque.biasVector = CIVector(x: 0, y: 0, z: 0, w: 1)
            backgroundFilters = [blur, opaque]
            layer?.masksToBounds = true
        }
        required init?(coder: NSCoder) { nil }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Marker { Marker() }
    func updateNSView(_ v: Marker, context: Context) {
        v.items = items
        v.height = height
        v.lines = lines
        v.spans = spans
        v.measureSoon()
    }
}

/// Marks a toolbar item that is only room between others.
struct NothingToBlur: NSViewRepresentable {
    final class Mark: NSView {}
    func makeNSView(context: Context) -> Mark { Mark() }
    func updateNSView(_ v: Mark, context: Context) {}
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
                if let table = firstView(NSTableView.self, in: p) {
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

func firstView<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
    if let v = view as? T { return v }
    for s in view.subviews { if let v = firstView(type, in: s) { return v } }
    return nil
}

/// The pale rounded field above the message list.
struct SearchField: View {
    @Environment(AppModel.self) private var model
    @Environment(\.appearsActive) private var isActive
    @State private var isFocused = false

    var body: some View {
        @Bindable var model = model
        HStack(spacing: 4) {
            Menu {
                Section("Search Only") {
                    ForEach(Self.filters, id: \.1) { title, filter in Button(title) { add(filter) } }
                }
            } label: {
                Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(.secondary).opacity(isActive ? 1 : 0.5).frame(width: 16)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .help("Search Filters").accessibilityLabel("Search Filters")
            PlainTextField(prompt: "Search \(model.placeTitle)", text: $model.search, isFocused: $isFocused, focusRequests: model.searchRequests) {
                Task { await model.searchServer() }
            }
            if !model.search.isEmpty {
                Button { model.search = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 12)) }
                    .buttonStyle(.plain).foregroundStyle(.tertiary).accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 5)
        .frame(height: 24)
        .background(isFocused ? Style.content : Style.hover, in: .rect(cornerRadius: Style.radius))
        .overlay { RoundedRectangle(cornerRadius: Style.radius).strokeBorder(Color.accentColor, lineWidth: isFocused ? 2 : 0) }
    }

    private static let filters = [("From…", "from:"), ("To…", "to:"), ("Subject…", "subject:"), ("With Attachments", "has:attachment"), ("Unread", "is:unread"),
                                  ("Flagged", "is:flagged"), ("Last 7 Days", "newer_than:7d"), ("Older Than a Year", "older_than:1y")]

    /// The filters are plain text, so choosing one also shows how to type it.
    private func add(_ filter: String) {
        let old = model.search.trimmingCharacters(in: .whitespaces)
        model.search = (old.isEmpty ? "" : old + " ") + filter + (filter.hasSuffix(":") ? "" : " ")
        model.searchRequests += 1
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
                control.window?.makeFirstResponder(control.window?.contentView.flatMap { firstView(NSTableView.self, in: $0) })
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
        DispatchQueue.main.async { [weak f] in
            guard let f else { return }
            f.window?.makeFirstResponder(f)
            // After a filter from the menu, typing goes on. Otherwise it replaces the old search.
            if f.stringValue.hasSuffix(":") || f.stringValue.hasSuffix(" ") { f.currentEditor()?.selectedRange = NSRange(location: f.stringValue.utf16.count, length: 0) }
        }
    }
}
