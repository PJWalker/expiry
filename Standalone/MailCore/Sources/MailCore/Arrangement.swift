import Foundation

public enum ListGrouping: String, CaseIterable, Sendable {
    case sender, date, label, account, expiry, none

    public var title: String {
        switch self {
        case .sender: "Sender"
        case .date: "Date"
        case .label: "Label"
        case .account: "Account"
        case .expiry: "Expiry"
        case .none: "None"
        }
    }
}

public enum ListSort: String, CaseIterable, Sendable {
    case newest, oldest, sender, subject, unread, expiring

    public var title: String {
        switch self {
        case .newest: "Newest First"
        case .oldest: "Oldest First"
        case .sender: "Sender"
        case .subject: "Subject"
        case .unread: "Unread First"
        case .expiring: "Expiring Soonest"
        }
    }
}

public struct ConversationGroup: Identifiable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var conversations: [Conversation]

    public var unread: Int { conversations.filter(\.isUnread).count }
    public var newest: Date { conversations.map(\.latest.received).max() ?? .distantPast }
    /// The newest conversations, whatever the list is sorted by.
    public func mostRecent(_ count: Int) -> [Conversation] {
        Array(conversations.sorted { ($0.latest.received, $0.id) > ($1.latest.received, $1.id) }.prefix(count))
    }
}

extension Conversation {
    /// Who the conversation is with: the last person to write, other than you.
    /// In Sent and Drafts, and when nobody else has written, it's who you wrote to.
    public func correspondent(own: Set<String>, in view: MailView) -> Address {
        func isOther(_ a: Address) -> Bool { !own.contains(a.email.lowercased()) }
        let recipient = latest.to.first(where: isOther) ?? latest.to.first
        if view == .sent || view == .drafts { return recipient ?? Address(name: "No Recipient", email: "") }
        let senders = matching.reversed() + messages.reversed()
        return senders.map(\.from).first(where: isOther) ?? recipient ?? latest.from
    }

    /// The subject without "Re:" and "Fwd:", so replies sort with what they answer.
    var sortSubject: String {
        subject.replacingOccurrences(of: #"^((re|fwd?|aw|sv)\s*:\s*)+"#, with: "", options: [.regularExpression, .caseInsensitive])
    }
}

/// Sorts conversations and puts them in groups. A group takes the place of its first conversation,
/// so with the newest first, the group with the newest message leads.
/// Dates and expiry have an order of their own, which their groups keep.
public struct Arrangement: Sendable {
    public var grouping: ListGrouping
    public var sort: ListSort
    public var view: MailView
    public var own: Set<String>
    public var accountNames: [String: String]
    public var now: Date
    public var calendar: Calendar

    public init(grouping: ListGrouping, sort: ListSort, view: MailView = .inbox, own: Set<String> = [], accountNames: [String: String] = [:],
                now: Date = Date(), calendar: Calendar = .current) {
        self.grouping = grouping; self.sort = sort; self.view = view; self.own = own
        self.accountNames = accountNames; self.now = now; self.calendar = calendar
    }

    public func groups(_ conversations: [Conversation]) -> [ConversationGroup] {
        var groups: [ConversationGroup] = [], index: [String: Int] = [:], ranks: [String: Int] = [:]
        for c in sorted(conversations) {
            let (key, title, rank) = place(c)
            if let i = index[key] {
                groups[i].conversations.append(c)
            } else {
                index[key] = groups.count
                ranks[key] = rank
                groups.append(ConversationGroup(id: grouping.rawValue + ":" + key, title: title, conversations: [c]))
            }
        }
        guard grouping == .date || grouping == .expiry else {
            // Mail without a label comes last.
            return grouping == .label ? groups.filter { $0.id != "label:" } + groups.filter { $0.id == "label:" } : groups
        }
        let backwards = grouping == .date && sort == .oldest
        let ranked = groups.map { (group: $0, rank: ranks[String($0.id.dropFirst(grouping.rawValue.count + 1))] ?? 0) }
        return ranked.sorted { backwards ? $0.rank > $1.rank : $0.rank < $1.rank }.map(\.group)
    }

    private func sorted(_ cs: [Conversation]) -> [Conversation] {
        func newer(_ a: Conversation, _ b: Conversation) -> Bool { (a.latest.received, a.id) > (b.latest.received, b.id) }
        /// Sorts by text, then newest first. The text is worked out once per conversation.
        func byText(_ text: (Conversation) -> String) -> [Conversation] {
            cs.map { ($0, text($0)) }.sorted { a, b in
                switch a.1.localizedStandardCompare(b.1) {
                case .orderedAscending: true
                case .orderedDescending: false
                case .orderedSame: newer(a.0, b.0)
                }
            }.map(\.0)
        }
        switch sort {
        case .newest: return cs.sorted(by: newer)
        case .oldest: return cs.sorted { newer($1, $0) }
        case .sender: return byText { $0.correspondent(own: own, in: view).display }
        case .subject: return byText(\.sortSubject)
        case .unread: return cs.sorted { $0.isUnread != $1.isUnread ? $0.isUnread : newer($0, $1) }
        case .expiring:
            return cs.map { ($0, $0.expiresAt ?? .distantFuture) }.sorted { $0.1 != $1.1 ? $0.1 < $1.1 : newer($0.0, $1.0) }.map(\.0)
        }
    }

    /// The group a conversation belongs to. `rank` orders date and expiry groups.
    private func place(_ c: Conversation) -> (key: String, title: String, rank: Int) {
        switch grouping {
        case .none: return ("", "", 0)
        case .account: return (c.accountID, accountNames[c.accountID] ?? "Other", 0)
        case .label:
            let labels = c.userLabels
            return (labels.joined(separator: "\n"), labels.isEmpty ? "No Label" : labels.joined(separator: ", "), 0)
        case .sender:
            let a = c.correspondent(own: own, in: view)
            return (a.email.lowercased(), a.display, 0)
        case .expiry:
            if c.due != nil { return ("due", "Has a Due Date", 3) }
            guard let at = c.expiresAt else { return ("keep", "Not Expiring", 4) }
            let days = at.timeIntervalSince(now) / 86_400
            return days <= 1 ? ("day", "Within a Day", 0) : days <= 7 ? ("week", "Within a Week", 1) : ("later", "Later", 2)
        case .date:
            let d = c.latest.received
            let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: d), to: calendar.startOfDay(for: now)).day ?? 0
            if days <= 0 { return ("today", "Today", 0) }
            if days == 1 { return ("yesterday", "Yesterday", 1) }
            if days <= 7 { return ("week", "Previous 7 Days", 2) }
            if days <= 30 { return ("month", "Previous 30 Days", 3) }
            let p = calendar.dateComponents([.year, .month], from: d), n = calendar.dateComponents([.year, .month], from: now)
            let ago = ((n.year ?? 0) - (p.year ?? 0)) * 12 + (n.month ?? 0) - (p.month ?? 0)
            return ("\(p.year ?? 0)-\(p.month ?? 0)", d.formatted(.dateTime.month(.wide).year()), 4 + ago)
        }
    }
}
