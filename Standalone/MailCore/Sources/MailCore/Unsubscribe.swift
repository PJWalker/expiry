import Foundation

/// A way to leave a mailing list, from the message's List-Unsubscribe header (RFC 2369 and RFC 8058).
public enum Unsubscribe: Hashable, Sendable {
    /// One request does it, without a web page.
    case request(URL)
    case mail(to: String, subject: String, body: String)
    /// Has to be finished in the browser.
    case page(URL)

    /// Best first. Empty if the message offers none.
    public static func ways(_ part: MIMEPart) -> [Unsubscribe] {
        guard let header = part.header("List-Unsubscribe") else { return [] }
        let isOneClick = part.header("List-Unsubscribe-Post")?.filter { !$0.isWhitespace }.lowercased() == "list-unsubscribe=one-click"
        // Long addresses are folded over several lines, which leaves spaces in them.
        let urls = header.split(separator: "<").compactMap { piece in
            piece.firstIndex(of: ">").flatMap { URL(string: String(piece[..<$0]).filter { !$0.isWhitespace }) }
        }
        let pages = urls.filter { ["https", "http"].contains($0.scheme?.lowercased()) && $0.host()?.isEmpty == false }
        let requests = isOneClick ? pages.filter { $0.scheme?.lowercased() == "https" && isPublic($0) }.prefix(1).map(Unsubscribe.request) : []
        return requests + urls.compactMap(mail).prefix(1) + pages.prefix(1).map(Unsubscribe.page)
    }

    /// A message shouldn't be able to make the app send requests to devices on the user's own network.
    private static func isPublic(_ url: URL) -> Bool {
        guard let host = url.host()?.lowercased(), host.contains("."), !host.contains(":"), !host.hasSuffix(".local") else { return false }
        return host.contains { $0.isLetter }
    }

    private static func mail(_ url: URL) -> Unsubscribe? {
        guard url.scheme?.lowercased() == "mailto", let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let to = parts.path.split(separator: ",").first.map(String.init) ?? ""
        guard Address(email: to).isValid else { return nil }
        func item(_ name: String) -> String? { parts.queryItems?.first { $0.name.lowercased() == name }?.value.flatMap { $0.isEmpty ? nil : $0 } }
        return .mail(to: to, subject: item("subject") ?? "Unsubscribe", body: item("body") ?? "")
    }

    static func request(for url: URL) -> URLRequest {
        var r = URLRequest(url: url, timeoutInterval: 30)
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        r.httpBody = Data("List-Unsubscribe=One-Click".utf8)
        return r
    }

    /// Returns whether the sender confirmed it. Throws if it couldn't be reached.
    public static func send(to url: URL) async throws -> Bool {
        // Without cookies, as the standard asks.
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (_, response) = try await session.data(for: request(for: url), delegate: NoRedirects())
        return (200..<300).contains((response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    /// The standard forbids redirects. Following one would turn the request into a mere page visit that looks like success.
    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    }
}
