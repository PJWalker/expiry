/// Finds text in a message and highlights it. Run by the app, in a script world of its own:
/// the message's own scripts are off, and its page isn't changed.
public enum FindScript {
    /// For the page's style sheet.
    public static let style = "::highlight(expiry-find){background:#ffe48a;color:#000}::highlight(expiry-current){background:#ff9f0a;color:#000}"

    /// Argument `query`; an empty one removes the highlights. Returns the number of matches.
    public static let search = """
    CSS.highlights.delete('expiry-find'); CSS.highlights.delete('expiry-current');
    window.expiryFound = [];
    const words = query.trim();
    if (!words || !document.body) return 0;
    const block = n => { let e = n.parentElement; while (e && e !== document.body && getComputedStyle(e).display.startsWith('inline')) e = e.parentElement; return e; };
    const nodes = [], starts = []; let text = '', last = null, n;
    const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
    while (n = walker.nextNode()) {
        if (/^(STYLE|SCRIPT|TITLE)$/.test(n.parentElement?.tagName)) continue;
        const b = block(n);
        if (b !== last && last) text += '\\u0000';   // words don't run on from one paragraph to the next
        last = b;
        nodes.push(n); starts.push(text.length); text += n.data;
    }
    const place = i => { let a = 0, b = starts.length - 1; while (a < b) { const m = (a + b + 1) >> 1; if (starts[m] <= i) a = m; else b = m - 1; } return a; };
    const pattern = new RegExp(words.replace(/[.*+?^${}()|[\\]\\\\]/g, '\\\\$&').replace(/\\s+/g, '\\\\s+'), 'gi');
    for (const m of text.matchAll(pattern)) {
        const a = place(m.index), b = place(m.index + m[0].length - 1), r = new Range();
        r.setStart(nodes[a], m.index - starts[a]); r.setEnd(nodes[b], m.index + m[0].length - starts[b]);
        if (r.getClientRects().length) window.expiryFound.push(r);   // not in hidden text
        if (window.expiryFound.length >= 1000) break;
    }
    if (window.expiryFound.length) CSS.highlights.set('expiry-find', new Highlight(...window.expiryFound));
    return window.expiryFound.length;
    """

    /// Argument `index`; -1 for none. Marks one match and returns where it is: x, y, width and height.
    public static let show = """
    CSS.highlights.delete('expiry-current');
    const r = (window.expiryFound ?? [])[index];
    if (!r) return null;
    const h = new Highlight(r); h.priority = 1;
    CSS.highlights.set('expiry-current', h);
    const b = r.getBoundingClientRect();
    return [b.x, b.y, b.width, b.height];
    """
}
