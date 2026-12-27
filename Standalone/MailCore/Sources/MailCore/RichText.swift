import AppKit

/// Formatted text as the editor holds it, and as the simple HTML that is sent and stored.
/// Quoted text stays marked with "> " in the editor, and is a block quote in HTML.
public enum RichText {
    public static let size: CGFloat = 13
    public static var font: NSFont { .systemFont(ofSize: size) }
    public static var base: [NSAttributedString.Key: Any] {
        [.font: font, .foregroundColor: NSColor.textColor, .paragraphStyle: NSParagraphStyle.default]
    }
    /// Marks the signature, so another account's can take its place. Never leaves the editor.
    static let signature = NSAttributedString.Key("ExpirySignature")
    /// Marks the message being answered or forwarded, which doesn't belong in a template.
    static let quoted = NSAttributedString.Key("ExpiryQuoted")
    /// Links in mail may only lead to these.
    static let schemes: Set<String> = ["http", "https", "mailto", "tel"]

    public static func plain(_ s: String) -> NSAttributedString { NSAttributedString(string: s, attributes: base) }

    // MARK: Lists

    /// The bullet or number the editor puts before a list item: tab, marker, tab.
    static func markerLength(_ paragraph: String) -> Int {
        paragraph.range(of: #"^\t[^\t\n]*\t"#, options: .regularExpression).map { (paragraph[$0] as Substring).utf16.count } ?? 0
    }

    static func list(numbered: Bool, depth: Int = 0) -> NSTextList {
        NSTextList(markerFormat: numbered ? NSTextList.MarkerFormat("{decimal}.") : depth % 2 == 0 ? .disc : .circle, options: 0)
    }

    static func isNumbered(_ l: NSTextList) -> Bool {
        ![.disc, .circle, .square, .hyphen, .box, .check, .diamond].contains(l.markerFormat)
    }

    static func listStyle(_ lists: [NSTextList]) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        guard !lists.isEmpty else { return p }
        let indent = CGFloat(lists.count) * 24
        p.textLists = lists
        p.tabStops = [NSTextTab(textAlignment: .left, location: indent - 14), NSTextTab(textAlignment: .left, location: indent)]
        p.headIndent = indent
        return p
    }

    private static func paragraphs(_ text: NSAttributedString, _ body: (_ content: NSRange, _ style: NSParagraphStyle, _ string: String) -> Void) {
        let s = text.string as NSString
        var i = 0
        while i < s.length {
            var end = 0, contentsEnd = 0
            s.getParagraphStart(nil, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: i, length: 0))
            let style = text.attribute(.paragraphStyle, at: i, effectiveRange: nil) as? NSParagraphStyle ?? .default
            let content = NSRange(location: i, length: contentsEnd - i)
            body(content, style, s.substring(with: content))
            i = end
        }
    }

    // MARK: To plain text

    public static func plainText(_ text: NSAttributedString) -> String {
        var lines: [String] = []
        paragraphs(text) { range, style, string in
            let marker = style.textLists.isEmpty ? 0 : markerLength(string)
            var line = ""
            text.enumerateAttribute(.link, in: NSRange(location: range.location + marker, length: range.length - marker)) { value, r, _ in
                let part = (text.string as NSString).substring(with: r)
                line += part
                // Otherwise the link would be lost.
                if let url = link(value), url != part, url != "mailto:" + part, url != "https://" + part { line += " <\(url)>" }
            }
            if marker > 0 {
                let symbol = (string as NSString).substring(to: marker).trimmingCharacters(in: .whitespaces)
                line = String(repeating: "  ", count: style.textLists.count - 1) + symbol + " " + line
            }
            lines.append(line.replacingOccurrences(of: "\u{2028}", with: "\n"))
        }
        return lines.joined(separator: "\n") + (text.string.hasSuffix("\n") ? "\n" : "")
    }

    /// Whether plain text would lose anything.
    public static func isFormatted(_ text: NSAttributedString) -> Bool {
        var found = false
        text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { a, _, stop in
            let p = a[.paragraphStyle] as? NSParagraphStyle
            if !css(a).isEmpty || !tags(a).isEmpty || p?.textLists.isEmpty == false || align(p) != nil { found = true; stop.pointee = true }
        }
        return found
    }

    // MARK: To HTML

    public static func html(_ text: NSAttributedString) -> String {
        var out = "", lists: [String] = [], quotes = 0
        func close(to depth: Int) { while lists.count > depth { out += "</li></\(lists.removeLast())>" } }
        paragraphs(text) { range, style, string in
            let wanted = style.textLists.map { isNumbered($0) ? "ol" : "ul" }
            var skip = 0
            if wanted.isEmpty {
                close(to: 0)
                let prefix = string.range(of: #"^(> ?)+"#, options: .regularExpression).map { String(string[$0]) } ?? ""
                skip = prefix.utf16.count
                let depth = prefix.filter { $0 == ">" }.count
                while quotes < depth { out += "<blockquote type=\"cite\" style=\"margin:0 0 0 6px;padding-left:8px;border-left:2px solid #b3b3b3\">"; quotes += 1 }
                while quotes > depth { out += "</blockquote>"; quotes -= 1 }
            } else {
                while quotes > 0 { out += "</blockquote>"; quotes -= 1 }
                skip = markerLength(string)
                let common = zip(lists, wanted).prefix { $0 == $1 }.count
                close(to: common)
                if lists.count == wanted.count { out += "</li><li>" }
                while lists.count < wanted.count { lists.append(wanted[lists.count]); out += "<\(lists.last!)><li>" }
            }
            var line = ""
            text.enumerateAttributes(in: NSRange(location: range.location + skip, length: range.length - skip)) { a, r, _ in
                line += inline((text.string as NSString).substring(with: r), a, isFirst: line.isEmpty, isLast: NSMaxRange(r) == NSMaxRange(range))
            }
            if wanted.isEmpty {
                let a = align(style).map { " style=\"text-align:\($0)\"" } ?? ""
                out += "<div\(a)>\(line.isEmpty ? "<br>" : line)</div>"
            } else { out += line }
        }
        close(to: 0)
        while quotes > 0 { out += "</blockquote>"; quotes -= 1 }
        return out
    }

    private static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func inline(_ s: String, _ a: [NSAttributedString.Key: Any], isFirst: Bool, isLast: Bool) -> String {
        var t = escape(s.replacingOccurrences(of: "\u{FFFC}", with: ""))
            .replacingOccurrences(of: "\t", with: "    ").replacingOccurrences(of: "\u{2028}", with: "<br>")
            .replacingOccurrences(of: "  ", with: "&nbsp; ")
        // Browsers drop a space at either end of a line.
        if isFirst, t.hasPrefix(" ") { t = "&nbsp;" + t.dropFirst() }
        if isLast, t.hasSuffix(" ") { t = t.dropLast() + "&nbsp;" }
        guard !t.isEmpty else { return "" }
        let style = css(a)
        if !style.isEmpty { t = "<span style=\"\(escape(style))\">\(t)</span>" }
        for (open, close) in tags(a) { t = open + t + close }
        return t
    }

    /// From the inside out.
    private static func tags(_ a: [NSAttributedString.Key: Any]) -> [(String, String)] {
        var out: [(String, String)] = []
        func on(_ k: NSAttributedString.Key) -> Bool { (a[k] as? Int ?? 0) != 0 }
        if on(.strikethroughStyle) { out.append(("<s>", "</s>")) }
        if on(.underlineStyle), a[.link] == nil { out.append(("<u>", "</u>")) }
        let traits = (a[.font] as? NSFont)?.fontDescriptor.symbolicTraits ?? []
        if traits.contains(.italic) { out.append(("<i>", "</i>")) }
        if traits.contains(.bold) { out.append(("<b>", "</b>")) }
        if let url = link(a[.link]) { out.append(("<a href=\"\(escape(url))\">", "</a>")) }
        return out
    }

    private static func link(_ value: Any?) -> String? {
        let s = (value as? URL)?.absoluteString ?? value as? String
        guard let s, let scheme = URL(string: s)?.scheme?.lowercased(), schemes.contains(scheme) else { return nil }
        return s
    }

    private static func css(_ a: [NSAttributedString.Key: Any]) -> String {
        var out: [String] = []
        if let f = a[.font] as? NSFont {
            // The system font's own name starts with a dot, and means nothing elsewhere.
            if let n = f.familyName, !n.hasPrefix(".") { out.append("font-family:'\(n.replacingOccurrences(of: "'", with: ""))'") }
            if abs(f.pointSize - size) > 0.1 { out.append("font-size:\(Int(f.pointSize.rounded()))px") }
        }
        // The normal colour follows light and dark mode, so it mustn't be fixed here.
        if a[.link] == nil, let c = a[.foregroundColor] as? NSColor, c.type != .catalog, let rgb = c.usingColorSpace(.sRGB) {
            out.append(String(format: "color:#%02x%02x%02x", Int((rgb.redComponent * 255).rounded()), Int((rgb.greenComponent * 255).rounded()), Int((rgb.blueComponent * 255).rounded())))
        }
        return out.joined(separator: ";")
    }

    private static func align(_ p: NSParagraphStyle?) -> String? {
        switch p?.alignment {
        case .center: "center"
        case .right: "right"
        case .justified: "justify"
        default: nil
        }
    }

    // MARK: From HTML

    /// Reads what `html` writes, and the same things in other people's HTML. Everything else is left out;
    /// unlike the system's HTML reader, this one never loads anything from the network.
    /// - keepsLook: with false, fonts, sizes, colours and alignment are dropped, for pasting.
    public static func attributed(html: String, keepsLook: Bool = true) -> NSAttributedString {
        var reader = Reader(keepsLook: keepsLook)
        reader.read(html)
        return reader.out
    }

    /// Text from another app, reduced to what fits in a message.
    public static func cleaned(_ pasted: NSAttributedString) -> NSAttributedString {
        let result = NSMutableAttributedString(attributedString: attributed(html: html(pasted), keepsLook: false))
        if pasted.string.hasSuffix("\n") { result.append(plain("\n")) }
        return result
    }

    private struct Reader {
        struct Look {
            var bold = false, italic = false, underline = false, strike = false
            var size: CGFloat?, family: String?, color: NSColor?, link: String?
            var alignment = NSTextAlignment.natural
        }
        let keepsLook: Bool
        let out = NSMutableAttributedString()
        private var open: [(tag: String, look: Look)] = []
        private var lists: [(list: NSTextList, count: Int)] = []
        private var quotes = 0
        private var pending = 0          // line breaks owed before the next content
        private var hasPrefix = false    // the line has its quote mark or bullet
        private var hasContent = false
        private var endsInSpace = true
        private var lineStyle = NSParagraphStyle.default
        private var look: Look { open.last?.look ?? Look() }

        init(keepsLook: Bool) { self.keepsLook = keepsLook }

        private static let token = try! NSRegularExpression(pattern: #"(?is)<!--.*?-->|<(style|script|head|title)\b.*?</\1\s*>|<[a-z/!][^>]*>|[^<]+|<"#)
        private static let attribute = try! NSRegularExpression(pattern: #"([a-zA-Z-]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+))"#)
        private static let void: Set<String> = ["br", "img", "hr", "meta", "link", "input", "wbr", "col"]
        private static let blocks: Set<String> = ["div", "p", "h1", "h2", "h3", "h4", "h5", "h6", "tr", "table", "ul", "ol", "li", "blockquote", "pre", "section", "article", "header", "footer"]

        mutating func read(_ html: String) {
            let ns = html as NSString
            for m in Self.token.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
                let t = ns.substring(with: m.range)
                if t.hasPrefix("<!--") || m.range(at: 1).location != NSNotFound || t.hasPrefix("<!") { continue }
                if t.hasPrefix("</") { end(name(t.dropFirst(2))) }
                else if t.hasPrefix("<"), t.count > 1 { start(name(t.dropFirst()), t) }
                else { text(t) }
            }
        }

        private func name(_ s: Substring) -> String { s.prefix { $0.isLetter || $0.isNumber }.lowercased() }

        private mutating func start(_ tag: String, _ raw: String) {
            var a: [String: String] = [:]
            let ns = raw as NSString
            for m in Self.attribute.matches(in: raw, range: NSRange(location: 0, length: ns.length)) {
                for i in 2...4 where m.range(at: i).location != NSNotFound {
                    a[ns.substring(with: m.range(at: 1)).lowercased()] = PlainText.entities(ns.substring(with: m.range(at: i)))
                }
            }
            if Self.blocks.contains(tag), hasContent { blockEdge() }
            if tag == "br" { return lineBreak() }
            guard !Self.void.contains(tag) else { return }
            var l = look
            switch tag {
            case "b", "strong", "h1", "h2", "h3", "h4", "h5", "h6": l.bold = true
            case "i", "em": l.italic = true
            case "u", "ins": l.underline = true
            case "s", "strike", "del": l.strike = true
            case "a": l.link = a["href"].flatMap { RichText.link($0) }
            case "font": l.color = a["color"].flatMap(Self.color) ?? l.color
            case "ul", "ol":
                lists.append((RichText.list(numbered: tag == "ol", depth: lists.count), 0))
            case "li": bullet()
            case "blockquote": quotes += 1
            default: break
            }
            style(a["style"] ?? "", tag, &l)
            open.append((tag, l))
        }

        private mutating func end(_ tag: String) {
            guard let i = open.lastIndex(where: { $0.tag == tag }) else { return }
            // Closing something also closes what was left open inside it.
            for (t, _) in open[i...].reversed() {
                if Self.blocks.contains(t) { blockEdge() }
                if t == "p", pending > 0, lists.isEmpty { pending = 2 }
                if t == "ul" || t == "ol", !lists.isEmpty { lists.removeLast() }
                if t == "blockquote" { quotes -= 1 }
            }
            open.removeSubrange(i...)
        }

        /// The page's own font and size are the same as the editor's, so only text elements count.
        private func style(_ css: String, _ tag: String, _ l: inout Look) {
            for rule in css.split(separator: ";") {
                let parts = rule.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                guard parts.count == 2, tag != "body", tag != "html" else { continue }
                let value = parts[1].lowercased()
                switch parts[0].lowercased() {
                case "font-weight": l.bold = value.hasPrefix("bold") || (Int(value) ?? 400) >= 600
                case "font-style": l.italic = value == "italic" || value == "oblique"
                case "text-decoration", "text-decoration-line":
                    if value.contains("underline") { l.underline = true }
                    if value.contains("line-through") { l.strike = true }
                case "font-size":
                    if let n = Double(value.prefix { $0.isNumber || $0 == "." }), n >= 6, n <= 96 {
                        if value.hasSuffix("px") { l.size = CGFloat(n) } else if value.hasSuffix("pt") { l.size = CGFloat(n * 4 / 3) }
                    }
                case "font-family":
                    let f = parts[1].split(separator: ",").first.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "'\" ")) } ?? ""
                    l.family = f.hasPrefix("-") || f.isEmpty ? nil : f
                case "color": l.color = Self.color(value) ?? l.color
                case "text-align": l.alignment = ["center": .center, "right": .right, "justify": .justified][value] ?? .natural
                default: break
                }
            }
        }

        private static func color(_ s: String) -> NSColor? {
            var n: [Double] = []
            if s.hasPrefix("#") {
                var hex = String(s.dropFirst())
                if hex.count == 3 { hex = hex.map { "\($0)\($0)" }.joined() }
                guard hex.count == 6, let v = Int(hex, radix: 16) else { return nil }
                n = [v >> 16, v >> 8 & 255, v & 255].map(Double.init)
            } else if s.hasPrefix("rgb") {
                n = s.split { !$0.isNumber && $0 != "." }.compactMap { Double($0) }
            }
            guard n.count >= 3 else { return nil }
            return NSColor(srgbRed: min(1, n[0] / 255), green: min(1, n[1] / 255), blue: min(1, n[2] / 255), alpha: 1)
        }

        private var attributes: [NSAttributedString.Key: Any] {
            let l = look
            var a = RichText.base
            var font = RichText.font
            if keepsLook {
                let size = l.size ?? RichText.size
                font = l.family.flatMap { NSFontManager.shared.font(withFamily: $0, traits: [], weight: 5, size: size) } ?? .systemFont(ofSize: size)
                if let c = l.color, l.link == nil { a[.foregroundColor] = c }
            }
            a[.font] = RichText.font(font, bold: l.bold, italic: l.italic)
            if l.underline { a[.underlineStyle] = NSUnderlineStyle.single.rawValue }
            if l.strike { a[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let link = l.link.flatMap(URL.init(string:)) { a[.link] = link }
            a[.paragraphStyle] = lineStyle
            return a
        }

        private func plain(_ s: String) { out.append(NSAttributedString(string: s, attributes: RichText.base.merging([.paragraphStyle: lineStyle]) { $1 })) }

        private mutating func newline() {
            plain("\n")
            hasPrefix = false; hasContent = false; endsInSpace = true
        }

        /// A block starts or ends here, so what follows goes on a new line.
        private mutating func blockEdge() { if hasContent || hasPrefix { pending = max(pending, 1) } }

        /// Everything owed before the next text on a line.
        private mutating func beginLine() {
            while pending > 0 {
                newline()
                pending -= 1
                if pending > 0, quotes > 0 { mark() }
            }
            guard !hasPrefix, !hasContent else { return }
            let l = look
            if lists.isEmpty {
                let p = NSMutableParagraphStyle()
                if keepsLook { p.alignment = l.alignment }
                lineStyle = p
            } else { lineStyle = RichText.listStyle(lists.map(\.list)) }
            if quotes > 0, lists.isEmpty { mark() }
        }

        private mutating func mark() { plain(String(repeating: "> ", count: quotes)); hasPrefix = true }

        private mutating func bullet() {
            guard !lists.isEmpty else { return }
            if hasContent || hasPrefix { pending = 1 }
            while pending > 0 { newline(); pending -= 1 }
            lists[lists.count - 1].count += 1
            lineStyle = RichText.listStyle(lists.map(\.list))
            plain("\t" + lists.last!.list.marker(forItemNumber: lists.last!.count) + "\t")
            hasPrefix = true
        }

        private mutating func lineBreak() {
            beginLine()
            // Inside a list item, a new paragraph would be a new item.
            if !lists.isEmpty, hasContent { plain("\u{2028}"); endsInSpace = true; return }
            newline()
        }

        private mutating func text(_ raw: String) {
            var t = raw.replacingOccurrences(of: #"[ \t\r\n]+"#, with: " ", options: .regularExpression)
            if t.hasPrefix(" "), endsInSpace || pending > 0 || !hasContent { t.removeFirst() }
            guard !t.isEmpty else { return }
            t = PlainText.entities(t.replacingOccurrences(of: "&nbsp;", with: " "))
            beginLine()
            out.append(NSAttributedString(string: t, attributes: attributes))
            hasContent = true
            endsInSpace = raw.last?.isWhitespace == true
        }
    }

    static func font(_ f: NSFont, bold: Bool, italic: Bool) -> NSFont {
        var traits = f.fontDescriptor.symbolicTraits
        if bold { traits.insert(.bold) } else { traits.remove(.bold) }
        if italic { traits.insert(.italic) } else { traits.remove(.italic) }
        guard traits != f.fontDescriptor.symbolicTraits else { return f }
        return NSFont(descriptor: f.fontDescriptor.withSymbolicTraits(traits), size: f.pointSize) ?? f
    }

    // MARK: Signatures

    /// A new message's text: an empty line to write on, the signature, then any quoted text.
    public static func body(signature html: String, quoted: String = "") -> NSAttributedString {
        let out = NSMutableAttributedString(attributedString: plain("\n"))
        out.append(signatureBlock(html))
        let quote = NSMutableAttributedString(attributedString: plain(quoted))
        quote.addAttribute(self.quoted, value: true, range: NSRange(location: 0, length: quote.length))
        out.append(quote)
        return out
    }

    /// Always at least a line break, so there is a place for another account's signature.
    private static func signatureBlock(_ html: String) -> NSAttributedString {
        let out = NSMutableAttributedString(attributedString: plain("\n"))
        out.append(attributed(html: html))
        if out.length > 1 { out.append(plain("\n")) }
        out.addAttribute(signature, value: true, range: NSRange(location: 0, length: out.length))
        return out
    }

    /// The text with another signature, or nil if there's no place for one. What the user wrote into the old one stays.
    public static func replacingSignature(in text: NSAttributedString, with html: String) -> NSAttributedString? {
        var marked: [NSRange] = []
        text.enumerateAttribute(signature, in: NSRange(location: 0, length: text.length)) { v, r, _ in if v != nil { marked.append(r) } }
        guard let first = marked.first else { return nil }
        let out = NSMutableAttributedString(attributedString: text)
        for r in marked.dropFirst().reversed() { out.deleteCharacters(in: r) }
        out.replaceCharacters(in: first, with: signatureBlock(html))
        return out
    }

    /// What was written, without the signature, the quoted message and the empty lines around it. For saving as a template.
    public static func written(_ text: NSAttributedString) -> NSAttributedString {
        let out = NSMutableAttributedString(attributedString: replacingSignature(in: text, with: "") ?? text)
        out.enumerateAttribute(quoted, in: NSRange(location: 0, length: out.length), options: .reverse) { v, r, _ in
            if v != nil { out.deleteCharacters(in: r) }
        }
        while out.string.hasSuffix("\n") { out.deleteCharacters(in: NSRange(location: out.length - 1, length: 1)) }
        while out.string.hasPrefix("\n") { out.deleteCharacters(in: NSRange(location: 0, length: 1)) }
        return out
    }

    /// Text typed next to or in the signature or the quoted message isn't part of it.
    public static func typing(_ attributes: [NSAttributedString.Key: Any]) -> [NSAttributedString.Key: Any] {
        attributes.filter { $0.key != signature && $0.key != quoted }
    }
}
