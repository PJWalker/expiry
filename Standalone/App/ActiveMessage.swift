import AppKit
import SwiftUI

/// Which message of the pane shows its actions: the one under the pointer, or else the one at the top.
@MainActor @Observable
final class ActiveMessage {
    /// The message that reaches the top of the pane. None if something else is there, such as the summary.
    private(set) var top: String?
    private(set) var hovered: String?

    func isAtTop(_ id: String, isFirst: Bool) -> Bool { top.map { $0 == id } ?? isFirst }

    func set(top id: String, _ isTop: Bool) { change(\.top, id, isTop) }
    func set(hovered id: String, _ isHovered: Bool) { change(\.hovered, id, isHovered) }

    func remove(_ id: String) {
        set(top: id, false)
        set(hovered: id, false)
    }

    /// The next one can come before the last one goes, in either order.
    private func change(_ key: ReferenceWritableKeyPath<ActiveMessage, String?>, _ id: String, _ isOn: Bool) {
        if isOn, self[keyPath: key] != id { self[keyPath: key] = id } else if !isOn, self[keyPath: key] == id { self[keyPath: key] = nil }
    }
}

/// Tells whether the pointer is over the view it is in the background of. Unlike `onHover`, this also works over the text
/// of a message, which is a web view, and when mail scrolls by under a pointer that stays where it is.
struct PointerArea: NSViewRepresentable {
    let changed: (Bool) -> Void

    final class Area: NSView {
        var changed: (Bool) -> Void = { _ in }
        private var isInside = false
        private var observers: [NSObjectProtocol] = []

        override init(frame: NSRect) {
            super.init(frame: frame)
            clipsToBounds = true   // or its visible part, which is what is tracked, would be the whole pane
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        }
        required init?(coder: NSCoder) { nil }

        /// Nothing is entered or left when it is the mail that moves, by scrolling or because a message above has loaded.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window, let clip = enclosingScrollView?.contentView, let document = clip.documentView else { return }
            clip.postsBoundsChangedNotifications = true
            document.postsFrameChangedNotifications = true
            let sources: [(Notification.Name, AnyObject)] = [(NSView.boundsDidChangeNotification, clip), (NSView.frameDidChangeNotification, document), (NSWindow.didBecomeKeyNotification, window)]
            observers = sources.map { name, object in
                NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.look() }
                }
            }
        }

        private func look() {
            guard let window, window.isKeyWindow else { return }
            set(visibleRect.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)))
        }

        override func mouseEntered(with event: NSEvent) { set(true) }
        override func mouseExited(with event: NSEvent) { set(false) }

        private func set(_ inside: Bool) {
            guard inside != isInside else { return }
            isInside = inside
            DispatchQueue.main.async { [changed] in changed(inside) }   // not in the middle of a layout
        }
    }

    func makeNSView(context: Context) -> Area { Area() }
    func updateNSView(_ v: Area, context: Context) { v.changed = changed }
}
