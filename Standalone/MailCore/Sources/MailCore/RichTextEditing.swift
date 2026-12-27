import AppKit

/// What the formatting buttons do to a text view. Every change can be undone.
@MainActor
public enum RichTextEditing {
    public struct State: Equatable, Sendable {
        public var bold = false, italic = false, underline = false, strike = false, bullets = false, numbers = false, link: String?
        public init() {}
    }

    public static func state(_ v: NSTextView) -> State {
        var s = State()
        let r = v.selectedRange(), length = v.textStorage?.length ?? 0
        let a = r.length > 0 && r.location < length ? v.textStorage!.attributes(at: r.location, effectiveRange: nil) : v.typingAttributes
        let traits = (a[.font] as? NSFont)?.fontDescriptor.symbolicTraits ?? []
        s.bold = traits.contains(.bold)
        s.italic = traits.contains(.italic)
        s.underline = (a[.underlineStyle] as? Int ?? 0) != 0
        s.strike = (a[.strikethroughStyle] as? Int ?? 0) != 0
        if let l = (a[.paragraphStyle] as? NSParagraphStyle)?.textLists.last { s.numbers = RichText.isNumbered(l); s.bullets = !s.numbers }
        s.link = (a[.link] as? URL)?.absoluteString ?? a[.link] as? String
        return s
    }

    public static func toggleBold(_ v: NSTextView) {
        let on = !state(v).bold
        restyle(v) { a in
            let f = a[.font] as? NSFont ?? RichText.font
            a[.font] = RichText.font(f, bold: on, italic: f.fontDescriptor.symbolicTraits.contains(.italic))
        }
    }

    public static func toggleItalic(_ v: NSTextView) {
        let on = !state(v).italic
        restyle(v) { a in
            let f = a[.font] as? NSFont ?? RichText.font
            a[.font] = RichText.font(f, bold: f.fontDescriptor.symbolicTraits.contains(.bold), italic: on)
        }
    }

    public static func toggleUnderline(_ v: NSTextView) { toggleLine(v, .underlineStyle, !state(v).underline) }
    public static func toggleStrike(_ v: NSTextView) { toggleLine(v, .strikethroughStyle, !state(v).strike) }

    private static func toggleLine(_ v: NSTextView, _ key: NSAttributedString.Key, _ on: Bool) {
        restyle(v) { $0[key] = on ? NSUnderlineStyle.single.rawValue : nil }
    }

    /// Back to normal text. Lists stay.
    public static func clear(_ v: NSTextView) {
        restyle(v) { a in
            let kept = a.filter { $0.key == .paragraphStyle || $0.key == RichText.signature || $0.key == RichText.quoted }
            a = RichText.base.merging(kept) { $1 }
        }
    }

    /// Changes the selected text, or what is typed next.
    private static func restyle(_ v: NSTextView, _ change: (inout [NSAttributedString.Key: Any]) -> Void) {
        let r = v.selectedRange()
        guard r.length > 0, let storage = v.textStorage else { return change(&v.typingAttributes) }
        let new = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: r))
        new.enumerateAttributes(in: NSRange(location: 0, length: new.length)) { old, range, _ in
            var a = old
            change(&a)
            new.setAttributes(a, range: range)
        }
        replace(v, r, new, select: r)
    }

    /// The text a link is for, and where it leads now. With only the insertion point in a link, the whole link is meant.
    public static func linkTarget(_ v: NSTextView) -> (range: NSRange, link: String?) {
        var r = v.selectedRange()
        guard let storage = v.textStorage, r.location < storage.length, let value = storage.attribute(.link, at: r.location, effectiveRange: nil) else { return (r, nil) }
        if r.length == 0 { _ = storage.attribute(.link, at: r.location, longestEffectiveRange: &r, in: NSRange(location: 0, length: storage.length)) }
        return (r, (value as? URL)?.absoluteString ?? value as? String)
    }

    /// Links the selection, or inserts the address if nothing is selected. An empty address removes the link.
    /// Returns false if it isn't a web or mail address.
    @discardableResult
    public static func setLink(_ v: NSTextView, _ typed: String) -> Bool {
        guard let storage = v.textStorage else { return false }
        var s = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        let r = linkTarget(v).range
        guard !s.isEmpty else {
            guard r.length > 0 else { return true }
            let new = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: r))
            new.removeAttribute(.link, range: NSRange(location: 0, length: new.length))
            replace(v, r, new, select: r)
            return true
        }
        let shown = s
        if s.range(of: #"^[A-Za-z][A-Za-z0-9+.-]*:(?!\d)"#, options: .regularExpression) == nil {
            s = Address(email: s).isValid ? "mailto:" + s : "https://" + s
        }
        guard let url = URL(string: s), let scheme = url.scheme?.lowercased(), RichText.schemes.contains(scheme) else { return false }
        var plain = v.typingAttributes
        plain[.link] = nil
        let new = r.length > 0 ? NSMutableAttributedString(attributedString: storage.attributedSubstring(from: r))
            : NSMutableAttributedString(string: shown, attributes: plain)
        new.addAttribute(.link, value: url, range: NSRange(location: 0, length: new.length))
        replace(v, r, new, select: NSRange(location: r.location + new.length, length: 0))
        v.typingAttributes = plain   // what's typed next isn't part of the link
        return true
    }

    /// Turns the selected paragraphs into a list, or back into text if they already are one.
    public static func toggleList(_ v: NSTextView, numbered: Bool) {
        guard let storage = v.textStorage else { return }
        let s = storage.string as NSString, selection = v.selectedRange()
        let whole = s.paragraphRange(for: selection)
        var parts: [NSRange] = [], i = whole.location
        repeat {
            let p = s.paragraphRange(for: NSRange(location: i, length: 0))
            parts.append(p)
            i = NSMaxRange(p)
        } while i < NSMaxRange(whole)

        func lists(_ r: NSRange) -> [NSTextList] {
            // The empty last line has no text to ask.
            let style = r.length > 0 ? storage.attribute(.paragraphStyle, at: r.location, effectiveRange: nil) : v.typingAttributes[.paragraphStyle]
            return (style as? NSParagraphStyle)?.textLists ?? []
        }
        let isOn = parts.allSatisfy { lists($0).last.map(RichText.isNumbered) == numbered }
        let list = RichText.list(numbered: numbered)
        let style = RichText.listStyle(isOn ? [] : [list])
        let new = NSMutableAttributedString()
        var caret = selection.location
        for (n, r) in parts.enumerated() {
            let p = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: r))
            let old = lists(r).isEmpty ? 0 : RichText.markerLength(p.string)
            p.deleteCharacters(in: NSRange(location: 0, length: old))
            let marker = isOn ? "" : "\t\(list.marker(forItemNumber: n + 1))\t"
            p.insert(RichText.plain(marker), at: 0)
            p.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: p.length))
            if n == 0 { caret = max(r.location, caret - old) + marker.utf16.count }
            new.append(p)
        }
        let select = selection.length > 0 ? NSRange(location: whole.location, length: new.length) : NSRange(location: caret, length: 0)
        replace(v, whole, new, select: select)
        v.typingAttributes[.paragraphStyle] = style
    }

    /// Puts a template or pasted text at the insertion point.
    public static func insert(_ text: NSAttributedString, in v: NSTextView) {
        let r = v.selectedRange()
        replace(v, r, text, select: NSRange(location: r.location + text.length, length: 0))
    }

    /// Swaps the whole text, e.g. for another signature.
    public static func set(_ text: NSAttributedString, in v: NSTextView) {
        let at = min(v.selectedRange().location, text.length)
        replace(v, NSRange(location: 0, length: v.textStorage?.length ?? 0), text, select: NSRange(location: at, length: 0))
    }

    private static func replace(_ v: NSTextView, _ r: NSRange, _ new: NSAttributedString, select: NSRange) {
        guard v.shouldChangeText(in: r, replacementString: new.string) else { return }
        v.textStorage?.replaceCharacters(in: r, with: new)
        v.didChangeText()
        v.setSelectedRange(select)
    }
}
