import MailCore
import SwiftUI
import WebKit

enum MessageHTML {
    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    static func hasRemoteContent(_ c: MIMEPart.Content) -> Bool {
        c.html?.range(of: #"(?i)(src|background)\s*=\s*["']?\s*(https?:)?//|url\(\s*["']?\s*(https?:)?//"#, options: .regularExpression) != nil
    }

    /// For pages that can't run scripts, submit forms or, unless allowed, reach the network.
    private static func head(loadsRemote: Bool) -> String {
        let remote = loadsRemote ? " https: http:" : ""
        let policy = "default-src 'none'; style-src 'unsafe-inline'\(remote); img-src data:\(remote); font-src data:\(remote); media-src data:\(remote); form-action 'none'; base-uri 'none'"
        return "<!doctype html><meta charset=\"utf-8\"><meta http-equiv=\"Content-Security-Policy\" content=\"\(policy)\"><style>\(FindScript.style)</style>"
    }

    private static func withInlineImages(_ c: MIMEPart.Content, _ html: String) -> String {
        c.inline.reduce(html) { html, item in
            guard item.value.type.hasPrefix("image/") else { return html }
            return html.replacingOccurrences(of: "cid:\(item.key)", with: "data:\(item.value.type);base64,\(item.value.decoded.base64EncodedString())")
        }
    }

    private static func linked(_ plain: String) -> String {
        escape(plain).replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: #"\bhttps?://[^\s<>]+[^\s<>.,;:!?)\]]"#, with: "<a href=\"$0\">$0</a>", options: .regularExpression)
    }

    static func page(_ c: MIMEPart.Content, loadsRemote: Bool) -> String {
        let head = Self.head(loadsRemote: loadsRemote)
        if var html = c.html {
            // The view is as tall as its content, so content as tall as the view would grow at every resize.
            html = html.replacingOccurrences(of: #"(?i)([:\s(]\d*\.?\d+)[dls]?vh\b"#, with: "$1px", options: .regularExpression)
            html = withInlineImages(c, html)
            // HTML mail is designed for a white page.
            return "\(head)<style>html{background:#fff;color:#000}body{margin:8px 0;font:13px -apple-system;overflow-wrap:break-word}img{max-width:100%;height:auto}</style>\(html)<style>html,body{height:auto!important;min-height:0!important}</style>"
        }
        return "\(head)<style>:root{color-scheme:light dark}html{background:transparent}body{margin:0;font:13px/1.45 -apple-system;white-space:pre-wrap;overflow-wrap:break-word}</style>\(linked(c.plain ?? ""))"
    }

    /// One page with all the messages. Each is in a shadow tree, so that its styles don't reach the others.
    static func printed(_ messages: [(MessageRecord, MIMEPart.Content)], loadsRemote: Bool) -> String {
        head(loadsRemote: loadsRemote) + """
        <style>body{margin:0;font:12px/1.4 -apple-system;color:#000}header{margin-bottom:12px;padding-bottom:8px;border-bottom:1px solid #999}
        section+section{margin-top:28px}h1{font-size:15px;margin:0 0 6px}header p{margin:0}</style>
        """ + messages.map { m, c in
            func line(_ name: String, _ value: String) -> String { value.isEmpty ? "" : "<p><b>\(name):</b> \(escape(value))</p>" }
            let body = c.html.map { withInlineImages(c, $0) } ?? "<div style=\"white-space:pre-wrap\">\(linked(c.plain ?? ""))</div>"
            let files = c.attachments.compactMap(\.filename).joined(separator: ", ")
            return "<section><header><h1>\(escape(m.subject.isEmpty ? "(No Subject)" : m.subject))</h1>"
                + line("From", m.from.full) + line("To", m.to.map(\.full).joined(separator: ", ")) + line("Cc", m.cc.map(\.full).joined(separator: ", "))
                + line("Date", m.received.formatted(date: .complete, time: .shortened)) + line("Attachments", files)
                + "</header><div><template shadowrootmode=\"open\"><style>img{max-width:100%;height:auto}</style>\(body)</template></div></section>"
        }.joined()
    }
}

/// Shows one message at its full height; the conversation around it scrolls.
struct MessageWebView: NSViewRepresentable {
    let html: String
    let finder: MessageFinder
    @Binding var height: CGFloat

    final class PassthroughWebView: WKWebView {
        var widthChanged: () -> Void = {}
        override func setFrameSize(_ size: NSSize) {
            let old = frame.width
            super.setFrameSize(size)
            if abs(old - size.width) > 0.5 { widthChanged() }
        }
        override func scrollWheel(with event: NSEvent) {
            // Vertical scrolling belongs to the conversation, sideways scrolling to wide messages.
            if abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) { super.scrollWheel(with: event) }
            else { nextResponder?.scrollWheel(with: event) }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let c = WKWebViewConfiguration()
        c.defaultWebpagePreferences.allowsContentJavaScript = false
        c.websiteDataStore = .nonPersistent()   // no cookies between messages
        let v = PassthroughWebView(frame: .zero, configuration: c)
        v.navigationDelegate = context.coordinator
        let coordinator = context.coordinator
        v.widthChanged = { [weak v] in if let v { coordinator.measure(v) } }
        v.setValue(false, forKey: "drawsBackground")
        return v
    }

    func updateNSView(_ v: WKWebView, context: Context) {
        context.coordinator.setHeight = { height = $0 }
        context.coordinator.loaded = finder.loaded
        if context.coordinator.shown != html {
            context.coordinator.shown = html
            v.loadHTMLString(html, baseURL: nil)
        }
        // Measured when loaded or resized, not here: mail sized to the window would grow for ever.
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var shown: String?
        var setHeight: (CGFloat) -> Void = { _ in }
        var loaded: (WKWebView) -> Void = { _ in }

        func measure(_ v: WKWebView) {
            // Works although the message's own scripts are off: this one comes from the app.
            v.evaluateJavaScript("document.body ? Math.max(document.body.scrollHeight, document.body.getBoundingClientRect().bottom + 12) : 0") { [weak self] value, _ in
                guard let h = value as? Double, h > 0 else { return }
                self?.setHeight(min(CGFloat(h), 30_000))
            }
        }

        func webView(_ v: WKWebView, didFinish _: WKNavigation!) { measure(v); loaded(v) }

        func webView(_ v: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard action.navigationType != .other || action.request.url?.absoluteString != "about:blank" else { return .allow }
            // Links open in the browser. Nothing else may navigate.
            if action.navigationType == .linkActivated, let url = action.request.url,
               ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") { NSWorkspace.shared.open(url) }
            return .cancel
        }
    }
}
