import Foundation

/// A conversation as text that is short enough for the on-device model.
public enum ThreadDigest {
    /// What one message adds: without what it quotes, and without the signature.
    public static func ownText(_ s: String) -> String {
        var kept: [String] = [], skipsNext = false
        let lines = s.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        for (i, line) in lines.enumerated() {
            if skipsNext { skipsNext = false; continue }
            let t = line.trimmingCharacters(in: .whitespaces)
            let next = i + 1 < lines.count ? lines[i + 1].trimmingCharacters(in: .whitespaces) : ""
            // The signature, or Outlook's way of quoting.
            if line == "-- " || t.has(#"^-{2,} ?original message ?-{2,}$|^_{20,}$"#) || t.hasPrefix("From: ") && next.hasPrefix("Sent: ") { break }
            if t.hasPrefix(">") { continue }
            // "On 3 May, Ann wrote:" can take two lines.
            let intro = #"^on .{6,200}\bwrote: *$"#
            if t.has(intro) { continue }
            if t.has(#"^on "#), (t + " " + next).has(intro) { skipsNext = true; continue }
            kept.append(line)
        }
        return PlainText.tidy(kept.joined(separator: "\n"))
    }

    /// Oldest first. When there isn't room for everything, the newest messages get the most of it.
    public static func text(_ messages: [(from: String, date: String, text: String)], limit: Int) -> String {
        let messages = messages.map { ($0.from, $0.date, ownText($0.text)) }
        let fits = messages.reduce(0) { $0 + $1.0.count + $1.1.count + $1.2.count + 10 } <= limit
        var room = limit, parts: [String] = []
        for (from, date, own) in messages.reversed() {
            let head = "From \(from), \(date):\n"
            let share = fits ? limit : min(max(200, room / 2), room - head.count)
            guard room > head.count + 40 else { break }
            let body = own.count > share ? String(own.prefix(share)) + "…" : own
            parts.append(head + body)
            room -= head.count + body.count + 2
        }
        return parts.reversed().joined(separator: "\n\n")
    }
}
