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

    /// The message as a page that can't run scripts, submit forms or, unless allowed, reach the network.
    static func page(_ c: MIMEPart.Content, loadsRemote: Bool) -> String {
        let remote = loadsRemote ? " https: http:" : ""
        let policy = "default-src 'none'; style-src 'unsafe-inline'\(remote); img-src data:\(remote); font-src data:\(remote); media-src data:\(remote); form-action 'none'; base-uri 'none'"
        let head = "<meta charset=\"utf-8\"><meta http-equiv=\"Content-Security-Policy\" content=\"\(policy)\">"
        if var html = c.html {
            // The view is as tall as its content, so content as tall as the view would grow at every resize.
            html = html.replacingOccurrences(of: #"(?i)([:\s(]\d*\.?\d+)[dls]?vh\b"#, with: "$1px", options: .regularExpression)
            for (id, part) in c.inline where part.type.hasPrefix("image/") {
                html = html.replacingOccurrences(of: "cid:\(id)", with: "data:\(part.type);base64,\(part.decoded.base64EncodedString())")
            }
            // HTML mail is designed for a white page.
            return "<!doctype html>\(head)<style>html{background:#fff;color:#000}body{margin:8px 0;font:13px -apple-system;overflow-wrap:break-word}img{max-width:100%;height:auto}</style>\(html)<style>html,body{height:auto!important;min-height:0!important}</style>"
        }
        let text = escape(c.plain ?? "").replacingOccurrences(of: "\r\n", with: "\n")
        let linked = text.replacingOccurrences(of: #"\bhttps?://[^\s<>]+[^\s<>.,;:!?)\]]"#, with: "<a href=\"$0\">$0</a>", options: .regularExpression)
        return "<!doctype html>\(head)<style>:root{color-scheme:light dark}html{background:transparent}body{margin:0;font:13px/1.45 -apple-system;white-space:pre-wrap;overflow-wrap:break-word}</style>\(linked)"
    }
}

/// Shows one message at its full height; the conversation around it scrolls.
struct MessageWebView: NSViewRepresentable {
    let html: String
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
        if context.coordinator.shown != html {
            context.coordinator.shown = html
            v.loadHTMLString(html, baseURL: nil)
        }
        // Measured when loaded or resized, not here: mail sized to the window would grow for ever.
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var shown: String?
        var setHeight: (CGFloat) -> Void = { _ in }

        func measure(_ v: WKWebView) {
            // Works although the message's own scripts are off: this one comes from the app.
            v.evaluateJavaScript("document.body ? Math.max(document.body.scrollHeight, document.body.getBoundingClientRect().bottom + 12) : 0") { [weak self] value, _ in
                guard let h = value as? Double, h > 0 else { return }
                self?.setHeight(min(CGFloat(h), 30_000))
            }
        }

        func webView(_ v: WKWebView, didFinish _: WKNavigation!) { measure(v) }

        func webView(_ v: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard action.navigationType != .other || action.request.url?.absoluteString != "about:blank" else { return .allow }
            // Links open in the browser. Nothing else may navigate.
            if action.navigationType == .linkActivated, let url = action.request.url,
               ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") { NSWorkspace.shared.open(url) }
            return .cancel
        }
    }
}
