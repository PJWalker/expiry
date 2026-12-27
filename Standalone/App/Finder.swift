import MailCore
import SwiftUI
import WebKit

/// Find in the message pane. It covers every message shown there, each of which is a web view of its own.
@MainActor @Observable
final class MessageFinder {
    private struct Match { let view: WKWebView; let index: Int }

    private(set) var isShown = false
    var text = "" { didSet { if text != oldValue { hasStepped = false; search(after: .milliseconds(150)) } } }
    /// Goes up when the field should take the keyboard.
    private(set) var focusRequests = 0
    private(set) var count = 0
    /// From 1, or 0 without a match.
    private(set) var position = 0
    /// The user has moved from the first match. Until then, a message that loads above it can bring a new first one.
    @ObservationIgnored private var hasStepped = false
    @ObservationIgnored private var matches: [Match] = []
    @ObservationIgnored private let views = NSHashTable<WKWebView>.weakObjects()
    @ObservationIgnored private var running: Task<Void, Never>?

    var isSearching: Bool { isShown && !text.trimmingCharacters(in: .whitespaces).isEmpty }

    func show() {
        focusRequests += 1
        guard !isShown else { return }
        isShown = true
        search()
    }

    func close() {
        isShown = false
        search()   // clears the highlights
    }

    /// A message has appeared or changed.
    func loaded(_ v: WKWebView) {
        views.add(v)
        if isSearching { search(after: .milliseconds(100), staysPut: true) }
    }

    func step(_ by: Int) {
        guard isShown, !matches.isEmpty else { return isShown ? NSSound.beep() : show() }
        hasStepped = true
        position = (position - 1 + by + matches.count) % matches.count + 1
        Task { await reveal() }
    }

    /// - staysPut: keep the current match and don't scroll, because the user did nothing.
    private func search(after pause: Duration = .zero, staysPut: Bool = false) {
        running?.cancel()
        running = Task {
            try? await Task.sleep(for: pause)
            guard !Task.isCancelled else { return }
            let query = isSearching ? text : ""
            var found: [Match] = []
            // From top to bottom, in window coordinates, which go up.
            let shown = views.allObjects.filter { $0.window != nil }.map { ($0, $0.convert($0.bounds, to: nil).maxY) }.sorted { $0.1 > $1.1 }
            for (view, _) in shown {
                let n = await run(FindScript.search, ["query": query], in: view) as? Int ?? 0
                guard !Task.isCancelled else { return }
                found += (0..<n).map { Match(view: view, index: $0) }
            }
            let old = matches.indices.contains(position - 1) ? matches[position - 1] : nil
            matches = found
            count = found.count
            let kept = staysPut && hasStepped ? old.flatMap { o in found.firstIndex { $0.view === o.view && $0.index == o.index } } : nil
            position = found.isEmpty ? 0 : (kept ?? 0) + 1
            await reveal(scrolls: kept == nil)
        }
    }

    private func reveal(scrolls: Bool = true) async {
        guard matches.indices.contains(position - 1) else { return }
        let m = matches[position - 1]
        for v in Set(matches.map(\.view)) where v !== m.view { _ = await run(FindScript.show, ["index": -1], in: v) }
        guard let r = await run(FindScript.show, ["index": m.index], in: m.view) as? [Double], r.count == 4, scrolls, let parent = m.view.superview else { return }
        // The message is as tall as its text, so it's the pane around it that scrolls. Some room keeps it clear of the edges and of the header.
        parent.scrollToVisible(m.view.convert(CGRect(x: 0, y: r[1] - 120, width: 1, height: r[3] + 190), to: parent))
    }

    private func run(_ script: String, _ arguments: [String: Any], in v: WKWebView) async -> Any? {
        try? await v.callAsyncJavaScript(script, arguments: arguments, in: nil, contentWorld: .defaultClient)
    }
}

/// Above the messages while finding.
struct FindBar: View {
    @Bindable var finder: MessageFinder
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "text.magnifyingglass").foregroundStyle(.secondary)
            TextField("Find in Messages", text: $finder.text).textFieldStyle(.plain).focused($isFocused)
                .onSubmit { finder.step(1); isFocused = true }
                .onExitCommand { finder.close() }
            if finder.isSearching {
                Text(finder.count == 0 ? "Not found" : "\(finder.position) of \(finder.count)").font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
            }
            Group {
                Button { finder.step(-1) } label: { Label("Find Previous", systemImage: "chevron.up") }.help("Find Previous")
                Button { finder.step(1) } label: { Label("Find Next", systemImage: "chevron.down") }.help("Find Next")
            }.disabled(finder.count == 0)
            Button { finder.close() } label: { Label("Close", systemImage: "xmark") }.help("Close")
        }
        .font(.system(size: 13))
        .buttonStyle(FlatButtonStyle(width: 24))
        .padding(.leading, 16).padding(.trailing, 8).padding(.vertical, 4)
        .background(Style.content, ignoresSafeAreaEdges: [])
        .overlay(alignment: .bottom) { HLine() }
        .onAppear { isFocused = true }
        .onChange(of: finder.focusRequests) { isFocused = true }
    }
}
