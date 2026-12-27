import AppKit
import MailCore
import WebKit

/// Prints messages one after the other, each with its headers.
@MainActor final class MailPrinter: NSObject, WKNavigationDelegate {
    /// Kept while printing, as nothing else holds on to it.
    private static var running: Set<MailPrinter> = []
    private let view: WKWebView
    private let window: NSWindow
    private let title: String

    static func print(_ messages: [(MessageRecord, MIMEPart.Content)], title: String, loadsRemote: Bool, in window: NSWindow) {
        let p = MailPrinter(title: title, window: window)
        running.insert(p)
        p.view.loadHTMLString(MessageHTML.printed(messages, loadsRemote: loadsRemote), baseURL: nil)
    }

    private init(title: String, window: NSWindow) {
        self.title = title
        self.window = window
        let c = WKWebViewConfiguration()
        c.defaultWebpagePreferences.allowsContentJavaScript = false
        c.websiteDataStore = .nonPersistent()
        view = WKWebView(frame: NSRect(x: 0, y: 0, width: 600, height: 800), configuration: c)
        super.init()
        view.navigationDelegate = self
    }

    func webView(_ v: WKWebView, didFinish _: WKNavigation!) {
        let info = NSPrintInfo.shared.copy() as! NSPrintInfo
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isHorizontallyCentered = false
        info.isVerticallyCentered = false
        info.leftMargin = 40; info.rightMargin = 40; info.topMargin = 40; info.bottomMargin = 40
        let op = v.printOperation(with: info)
        op.jobTitle = title
        op.view?.frame = NSRect(origin: .zero, size: info.paperSize)   // without a size, nothing is printed
        op.runModal(for: window, delegate: self, didRun: #selector(done(_:success:context:)), contextInfo: nil)
    }

    func webView(_ v: WKWebView, didFail _: WKNavigation!, withError _: Error) { Self.running.remove(self) }

    @objc private func done(_ op: NSPrintOperation, success: Bool, context: UnsafeMutableRawPointer?) { Self.running.remove(self) }
}
