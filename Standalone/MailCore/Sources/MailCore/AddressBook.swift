import Foundation

/// Suggests addresses while a recipient is typed: people from past mail and from Contacts, the likeliest first.
public struct AddressBook: Sendable {
    private struct Entry: Sendable {
        var address: Address
        var words: [String]
        var score: Double
    }
    private var entries: [Entry] = []

    public init() {}

    public init(messages: [MessageRecord], contacts: [Address] = [], own: Set<String> = [], now: Date = Date()) {
        var found: [String: (name: String, named: Date, score: Double)] = [:]
        func add(_ a: Address, _ date: Date, _ weight: Double) {
            let key = a.email.lowercased()
            guard a.isValid, !own.contains(key) else { return }
            var e = found[key] ?? ("", .distantPast, 0)
            // Recent mail counts for more. The newest name is the best one.
            e.score += weight / (1 + max(0, now.timeIntervalSince(date)) / (60 * 86_400))
            if !a.name.isEmpty, a.name.lowercased() != key, date >= e.named { e.name = a.name; e.named = date }
            found[key] = e
        }
        for m in messages where !m.isHidden {
            // By label, not by sender: spam often claims to be from the user.
            if m.labels.contains(Label.sent) { for a in m.to + m.cc { add(a, m.received, 10) } }
            else if !m.labels.contains(Label.drafts), !Self.isAutomatic(m.from.email) {
                add(m.replyTo.count == 1 && m.replyTo[0].email.lowercased() == m.from.email.lowercased() ? m.replyTo[0] : m.from, m.received, 1)
                if m.to.count + m.cc.count <= 20 { for a in m.to + m.cc { add(a, m.received, 0.3) } }
            }
        }
        // The user's own name for someone beats what mail says.
        for c in contacts { add(c, .distantFuture, 2) }
        entries = found.map { key, e in
            let a = Address(name: e.name, email: key)
            return Entry(address: a, words: Self.words(e.name) + Self.words(String(key.prefix { $0 != "@" })) + [key, String(key.drop { $0 != "@" }.dropFirst())], score: e.score)
        }
        .sorted { ($0.score, $1.address.email) > ($1.score, $0.address.email) }
    }

    public func suggestions(for typed: String, excluding taken: [Address] = [], limit: Int = 6) -> [Address] {
        let wanted = typed.contains("@") ? [Self.fold(typed.trimmingCharacters(in: .whitespaces))] : Self.words(typed)
        guard !wanted.isEmpty, wanted != [""] else { return [] }
        let taken = Set(taken.map { $0.email.lowercased() })
        return Array(entries.lazy.filter { e in
            !taken.contains(e.address.email) && wanted.allSatisfy { w in e.words.contains { $0.hasPrefix(w) } }
        }.prefix(limit).map(\.address))
    }

    /// The address being typed at the end of a list, and what comes before it.
    public static func split(_ field: String) -> (before: String, typed: String) {
        var quoted = false, start = field.startIndex
        for i in field.indices {
            if field[i] == "\"" { quoted.toggle() }
            if !quoted, field[i] == "," || field[i] == ";" { start = field.index(after: i) }
        }
        return (String(field[..<start]), field[start...].trimmingCharacters(in: .whitespaces))
    }

    /// The field's text once `a` replaces what's being typed, ready for the next address.
    public static func completing(_ field: String, with a: Address) -> String {
        let before = split(field).before
        return (before.isEmpty ? "" : before + " ") + a.full + ", "
    }

    private static func fold(_ s: String) -> String { s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
    private static func words(_ s: String) -> [String] { fold(s).split { !$0.isLetter && !$0.isNumber }.map(String.init) }

    static func isAutomatic(_ email: String) -> Bool {
        email.range(of: #"^[^@]*(no-?_?\.?reply|do-?not-?reply|mailer-daemon|bounces?\b|notifications?\b)"#, options: [.regularExpression, .caseInsensitive]) != nil
    }
}
