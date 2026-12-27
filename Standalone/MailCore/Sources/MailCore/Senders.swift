import Foundation

/// What a sender's address and name say about how to picture them.
public enum SenderIdentity {
    /// One or two letters: "Maya Chen" → "MC", "noreply@x.com" → "N".
    public static func initials(_ a: Address) -> String {
        // Without a name, only the part before the @ says who it is, and "no-reply" isn't two words.
        let isName = !a.display.contains("@")
        let words = (isName ? a.display : String(a.display.prefix { $0 != "@" })).split(separator: " ")
            .compactMap { $0.first { $0.isLetter || $0.isNumber } }
        guard let first = words.first else { return "?" }
        return (isName && words.count > 1 ? String(first) + String(words[words.count - 1]) : String(first)).uppercased()
    }

    /// A number that stays the same for an address, on every Mac and after every launch. Swift's own hash doesn't.
    public static func colorIndex(_ email: String, of count: Int) -> Int {
        let hash = email.lowercased().utf8.reduce(UInt32(2_166_136_261)) { ($0 ^ UInt32($1)) &* 16_777_619 }
        return Int(hash % UInt32(count))
    }

    /// The domain of the organisation behind an address, or nil if the domain says nothing about who wrote:
    /// everyone at gmail.com would get Google's logo.
    ///
    /// Only the organisation's own domain, because the part before it can be different for every recipient,
    /// and asking for that would tell the sender that the mail was seen.
    public static func organisation(_ email: String) -> String? {
        guard let host = email.lowercased().split(separator: "@").last, email.contains("@") else { return nil }
        let parts = host.split(separator: ".").map(String.init)
        guard parts.count > 1, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" } }),
              let top = parts.last, top.count > 1, !top.allSatisfy(\.isNumber),
              !["local", "localhost", "internal", "lan", "home", "invalid", "test", "example"].contains(top) else { return nil }
        // "example.co.uk", but "example.de".
        let second = parts[parts.count - 2]
        let isShared = top.count == 2 && countrySecondLevels.contains(second)
        let length = isShared ? 3 : 2
        guard parts.count >= length else { return nil }
        let domain = parts.suffix(length).joined(separator: ".")
        let name = parts[parts.count - length]
        return mailProviders.contains(domain) || mailProviderNames.contains(name) ? nil : domain
    }

    private static let countrySecondLevels: Set<String> = ["co", "com", "net", "org", "gov", "edu", "ac", "id", "asn", "ne", "or", "go", "gob", "govt", "gouv", "school", "nsw", "vic", "qld"]
    /// Providers with a domain in many countries.
    private static let mailProviderNames: Set<String> = ["gmail", "googlemail", "hotmail", "outlook", "live", "msn", "yahoo", "ymail", "gmx", "protonmail", "fastmail"]
    /// Personal mail, and services that send newsletters for others under their own name.
    private static let mailProviders: Set<String> = [
        "icloud.com", "me.com", "mac.com", "appleid.com", "aol.com", "proton.me", "pm.me", "rocketmail.com", "web.de", "t-online.de", "mail.com",
        "mail.ru", "yandex.ru", "yandex.com", "qq.com", "163.com", "126.com", "naver.com", "hey.com", "zoho.com", "tutanota.com", "tuta.io",
        "comcast.net", "verizon.net", "att.net", "sbcglobal.net", "cox.net", "btinternet.com", "sky.com", "orange.fr", "free.fr", "laposte.net", "wanadoo.fr",
        "libero.it", "bigpond.com", "bigpond.net.au", "optusnet.com.au", "iinet.net.au", "tpg.com.au", "on.net", "ozemail.com.au", "xtra.co.nz",
        "substack.com", "beehiiv.com", "ghost.io", "buttondown.email", "sendgrid.net", "mcsv.net", "mailchimpapp.net", "amazonses.com", "mailgun.org", "googlegroups.com", "groups.io",
    ]
}

/// Finds a site's icon in its home page.
public enum SiteIcon {
    /// Where to look, best first. Large icons made for phones' home screens beat the small ones made for tabs.
    public static func candidates(html: String, page: URL) -> [URL] {
        var found: [(url: URL, score: Int)] = []
        for tag in matches(#"(?is)<link\b[^>]*>"#, html) {
            guard let rel = attribute("rel", tag)?.lowercased(), let href = attribute("href", tag),
                  let url = URL(string: href.replacingOccurrences(of: "&amp;", with: "&"), relativeTo: page)?.absoluteURL, url.scheme == "https" else { continue }
            let size = attribute("sizes", tag)?.lowercased().split(separator: "x").first.flatMap { Int($0) }
            let words = rel.split(separator: " ")
            if words.contains(where: { $0.hasPrefix("apple-touch-icon") }) {
                found.append((url, 1000 + (size ?? 180)))
            } else if words.contains("icon") {
                let isVector = attribute("type", tag)?.contains("svg") == true || url.pathExtension.lowercased() == "svg"
                found.append((url, isVector ? 900 : size ?? 16))
            }
        }
        var urls: [URL] = []
        let small = found.filter { $0.score < 48 }, large = found.filter { $0.score >= 48 }
        for u in large.sorted(by: { $0.score > $1.score }).map(\.url) + [URL(string: "/apple-touch-icon.png", relativeTo: page)?.absoluteURL].compactMap({ $0 })
            + small.sorted(by: { $0.score > $1.score }).map(\.url) + [URL(string: "/favicon.ico", relativeTo: page)?.absoluteURL].compactMap({ $0 })
        where !urls.contains(u) { urls.append(u) }
        return urls
    }

    /// The logo in a BIMI record, which organisations publish in DNS for mail apps to show.
    public static func bimiLogo(_ record: String) -> URL? {
        let fields = record.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
        guard fields.first?.lowercased() == "v=bimi1",
              let l = fields.first(where: { $0.lowercased().hasPrefix("l=") }), let url = URL(string: String(l.dropFirst(2)).trimmingCharacters(in: .whitespaces)),
              url.scheme == "https", url.host != nil else { return nil }
        return url
    }

    private static func attribute(_ name: String, _ tag: String) -> String? {
        guard let r = try? NSRegularExpression(pattern: #"(?i)\s"# + name + #"\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+))"#),
              let m = r.firstMatch(in: tag, range: NSRange(tag.startIndex..., in: tag)) else { return nil }
        return (1...3).lazy.compactMap { Range(m.range(at: $0), in: tag) }.first.map { String(tag[$0]).trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    private static func matches(_ pattern: String, _ s: String) -> [String] {
        guard let r = try? NSRegularExpression(pattern: pattern) else { return [] }
        return r.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap { Range($0.range, in: s).map { String(s[$0]) } }
    }
}
