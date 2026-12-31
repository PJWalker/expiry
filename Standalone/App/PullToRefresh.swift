import AppKit
import SwiftUI

/// How far the message list is pulled down past its top. SwiftUI's own `refreshable` doesn't do this on the Mac.
@MainActor @Observable
final class Pull {
    /// How far to pull before it counts.
    static let enough: CGFloat = 50
    fileprivate(set) var distance: CGFloat = 0
}

/// Watches the list it is in the background of. Only a pull with the fingers on the trackpad counts,
/// not the bounce after a fast scroll to the top.
struct PullToRefresh: NSViewRepresentable {
    let pull: Pull
    let refresh: () -> Void

    final class Watcher: NSView {
        var pull: Pull?
        var refresh: () -> Void = {}
        private weak var scroll: NSScrollView?
        private var monitor: Any?
        private var observer: NSObjectProtocol?
        private var isTouching = false
        /// Once for each pull.
        private var hasFired = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] e in
                MainActor.assumeIsolated { self?.scrolled(e) }
                return e
            }
            DispatchQueue.main.async { [weak self] in self?.attach() }
        }

        private func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            if let observer { NotificationCenter.default.removeObserver(observer) }
            (monitor, observer, scroll, isTouching) = (nil, nil, nil, false)
            pull?.distance = 0
        }

        private func attach() {
            guard window != nil, scroll == nil else { return }
            var parent = superview
            while let p = parent {
                if let s = firstView(NSTableView.self, in: p)?.enclosingScrollView {
                    scroll = s
                    s.verticalScrollElasticity = .allowed   // also when all the mail fits
                    s.contentView.postsBoundsChangedNotifications = true
                    observer = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: s.contentView, queue: .main) { [weak self] _ in
                        MainActor.assumeIsolated { self?.moved() }
                    }
                    return
                }
                parent = p.superview
            }
        }

        private func scrolled(_ e: NSEvent) {
            if e.phase == .began {
                attach()
                hasFired = false
                isTouching = scroll.map { e.window === window && $0.bounds.contains($0.convert(e.locationInWindow, from: nil)) } ?? false
            } else if e.phase == .ended || e.phase == .cancelled || !e.momentumPhase.isEmpty {
                isTouching = false
            }
        }

        private func moved() {
            guard let scroll, let pull else { return }
            let distance = max(0, -scroll.contentInsets.top - scroll.contentView.bounds.minY)
            if pull.distance != distance { pull.distance = distance }
            guard isTouching, !hasFired, distance >= Pull.enough else { return }
            hasFired = true
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
            refresh()
        }
    }

    func makeNSView(context: Context) -> Watcher { Watcher() }
    func updateNSView(_ v: Watcher, context: Context) { v.pull = pull; v.refresh = refresh }
    static func dismantleNSView(_ v: Watcher, coordinator: ()) { v.removeFromSuperview() }
}

/// In the gap above the first row while pulling. A view of its own, so the list isn't redrawn with every step.
struct PullIndicator: View {
    let pull: Pull

    var body: some View {
        let part = min(1, pull.distance / Pull.enough)
        Image(systemName: "arrow.clockwise").font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
            .rotationEffect(.degrees(part * 270)).opacity(part)
            .frame(maxWidth: .infinity).frame(height: pull.distance).clipped()
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}
