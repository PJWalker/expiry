import Foundation

public struct Account: Codable, Identifiable, Hashable, Sendable {
    public struct Server: Codable, Hashable, Sendable {
        public var host: String
        public var port: Int
        public var security: ConnectionSecurity
        public init(host: String, port: Int, security: ConnectionSecurity) {
            self.host = host; self.port = port; self.security = security
        }
    }
    public enum SignIn: String, Codable, Sendable { case password, microsoft }

    public var id = UUID().uuidString
    public var label: String
    public var address: Address
    public var username: String
    public var imap: Server
    public var smtp: Server
    /// Nil in accounts saved before there was a choice, which all use a password.
    public var signIn: SignIn?
    /// Mail that arrived before this is only assessed when the user asks for it.
    public var addedAt = Date()

    public init(label: String, address: Address, username: String, imap: Server, smtp: Server, signIn: SignIn = .password) {
        self.label = label; self.address = address; self.username = username; self.imap = imap; self.smtp = smtp; self.signIn = signIn
    }

    public var usesMicrosoft: Bool { signIn == .microsoft }
}

public enum Provider: String, CaseIterable, Sendable {
    case gmail = "Gmail", iCloud = "iCloud", fastmail = "Fastmail", yahoo = "Yahoo", microsoft = "Outlook.com or Microsoft 365", other = "Other IMAP"

    public static func guess(email: String) -> Provider {
        let domain = email.split(separator: "@").last?.lowercased() ?? ""
        // Outlook.com has addresses in many countries, such as hotmail.co.uk and live.nl.
        if email.contains("@"), let first = domain.split(separator: ".").first, domain.contains("."),
           ["outlook", "hotmail", "live", "msn", "windowslive"].contains(first) { return .microsoft }
        return switch domain {
        case "gmail.com", "googlemail.com": .gmail
        case "icloud.com", "me.com", "mac.com": .iCloud
        case "fastmail.com", "fastmail.fm": .fastmail
        case "yahoo.com", "ymail.com", "yahoo.co.uk": .yahoo
        default: .other
        }
    }

    public func servers(for email: String) -> (imap: Account.Server, smtp: Account.Server) {
        let domain = email.split(separator: "@").last.map(String.init) ?? ""
        func pair(_ i: String, _ s: String, _ port: Int = 465) -> (Account.Server, Account.Server) {
            (.init(host: i, port: 993, security: .tls), .init(host: s, port: port, security: port == 465 ? .tls : .startTLS))
        }
        return switch self {
        case .gmail: pair("imap.gmail.com", "smtp.gmail.com")
        case .iCloud: pair("imap.mail.me.com", "smtp.mail.me.com", 587)
        case .fastmail: pair("imap.fastmail.com", "smtp.fastmail.com")
        case .yahoo: pair("imap.mail.yahoo.com", "smtp.mail.yahoo.com")
        // For work accounts. Outlook.com's SMTP server is set once Microsoft says which kind it is.
        case .microsoft: pair("outlook.office365.com", "smtp.office365.com", 587)
        case .other: pair("imap.\(domain)", "smtp.\(domain)")
        }
    }

    /// Where to create an app-specific password, if the provider needs one.
    public var passwordHelp: URL? {
        switch self {
        case .gmail: URL(string: "https://myaccount.google.com/apppasswords")
        case .iCloud: URL(string: "https://account.apple.com/account/manage")
        case .fastmail: URL(string: "https://app.fastmail.com/settings/security/integrations")
        case .yahoo: URL(string: "https://login.yahoo.com/account/security")
        case .microsoft, .other: nil
        }
    }
}

/// Gmail's model: a message has labels, and the Inbox is just one of them.
/// On other IMAP servers a message has exactly one label, the folder that holds it.
public enum Label {
    public static let inbox = "\\Inbox", sent = "\\Sent", drafts = "\\Drafts", trash = "\\Trash", junk = "\\Junk"
    public static let archive = "\\Archive", important = "\\Important", starred = "\\Starred"
    public static let system: Set<String> = [inbox, sent, drafts, trash, junk, archive, important, starred]

    public static func isUser(_ l: String) -> Bool { !system.contains(l) && !l.hasPrefix("\\") && !l.hasPrefix("[Gmail]") && !l.hasPrefix("[GoogleMail]") }

    static func canonical(gmail l: String) -> String {
        switch l.lowercased() {
        case "\\draft", "\\drafts": drafts
        case "\\spam", "\\junk": junk
        case "\\inbox": inbox
        case "\\sent": sent
        case "\\trash": trash
        case "\\important": important
        case "\\starred", "\\flagged": starred
        default: l
        }
    }

    static func of(_ box: MailboxInfo) -> String {
        switch box.role {
        case .inbox: inbox
        case .sent: sent
        case .drafts: drafts
        case .trash: trash
        case .junk: junk
        case .archive: archive
        default: box.name
        }
    }
}

public struct MessageRecord: Codable, Identifiable, Hashable, Sendable {
    public var id = UUID().uuidString
    public var accountID: String
    // Where the server has it. Changes only once the server confirms a move.
    public var mailbox: String
    public var uid: UInt32

    public var messageID: String
    public var references: [String] = []
    public var threadKey: String
    public var from: Address
    public var replyTo: [Address] = []
    public var to: [Address] = []
    public var cc: [Address] = []
    public var subject: String
    public var received: Date
    public var snippet = ""
    public var hasAttachments = false

    // What the user sees. Changes at once, ahead of the server.
    public var labels: Set<String>
    public var seen = false
    public var flagged = false
    public var answered = false

    public var expiry: Expiry?
    /// A due date counts as handling the message, so it never expires.
    public var due: Date?
    /// When expiry archived it.
    public var expiredAt: Date?
    /// Hidden from the Inbox until then. The server knows nothing of it, so other apps still show the message.
    public var snoozedUntil: Date?
    /// When it came back from being snoozed. The list treats that as its arrival.
    public var returnedAt: Date?

    public init(accountID: String, mailbox: String, uid: UInt32, messageID: String, from: Address, subject: String,
                received: Date, labels: Set<String>) {
        self.accountID = accountID; self.mailbox = mailbox; self.uid = uid; self.messageID = messageID
        self.from = from; self.subject = subject; self.received = received; self.labels = labels
        threadKey = ""
    }

    public var isInInbox: Bool { labels.contains(Label.inbox) }
    public var isHidden: Bool { labels.contains(Label.trash) || labels.contains(Label.junk) }
    /// Handled mail is never archived by expiry.
    public var isHandled: Bool { !isInInbox || flagged || due != nil || snoozedUntil != nil }
    public var arrived: Date { returnedAt ?? received }
    /// When expiry will archive it, if it still applies.
    public var expiresAt: Date? { isHandled ? nil : expiry?.archiveAt }
    public var userLabels: [String] { labels.filter(Label.isUser).sorted() }
}

/// What the list shows.
public enum MailView: Hashable, Codable, Sendable {
    case inbox, flagged, due, snoozed, expiring, expired, sent, drafts, all, junk, trash
    case label(String)

    public var title: String {
        switch self {
        case .inbox: "Inbox"
        case .flagged: "Flagged"
        case .due: "Due"
        case .snoozed: "Snoozed"
        case .expiring: "Expiring"
        case .expired: "Expired"
        case .sent: "Sent"
        case .drafts: "Drafts"
        case .all: "All Mail"
        case .junk: "Junk"
        case .trash: "Trash"
        case .label(let l): l
        }
    }

    public func contains(_ m: MessageRecord) -> Bool {
        switch self {
        case .junk: return m.labels.contains(Label.junk)
        case .trash: return m.labels.contains(Label.trash)
        default: break
        }
        guard !m.isHidden else { return false }
        return switch self {
        case .inbox: m.isInInbox && m.snoozedUntil == nil
        case .flagged: m.flagged
        case .due: m.due != nil
        case .snoozed: m.isInInbox && m.snoozedUntil != nil
        case .expiring: m.expiresAt != nil
        case .expired: m.expiredAt != nil && !m.isInInbox
        case .sent: m.labels.contains(Label.sent)
        case .drafts: m.labels.contains(Label.drafts)
        case .label(let l): m.labels.contains(l)
        case .all, .junk, .trash: true
        }
    }
}

public struct Conversation: Identifiable, Hashable, Sendable {
    public var id: String              // account + thread
    public var accountID: String
    public var messages: [MessageRecord]   // oldest first
    /// The messages that put it in the current view.
    public var matching: [MessageRecord]

    public init(id: String, accountID: String, messages: [MessageRecord], matching: [MessageRecord]) {
        self.id = id; self.accountID = accountID; self.messages = messages; self.matching = matching
    }

    public var latest: MessageRecord { matching.last ?? messages[messages.count - 1] }
    /// When its newest message arrived, or came back from being snoozed.
    public var arrived: Date { matching.map(\.arrived).max() ?? latest.arrived }
    public var snoozedUntil: Date? { messages.compactMap(\.snoozedUntil).min() }
    public var subject: String { messages[0].subject.isEmpty ? "(No Subject)" : messages[0].subject }
    public var isUnread: Bool { messages.contains { !$0.seen } }
    public var isFlagged: Bool { messages.contains { $0.flagged } }
    public var hasAttachments: Bool { messages.contains { $0.hasAttachments } }
    public var due: Date? { messages.compactMap(\.due).min() }
    public var userLabels: [String] { Set(messages.flatMap(\.userLabels)).sorted() }
    /// The conversation leaves the Inbox when its last Inbox message expires.
    public var expiresAt: Date? {
        let inbox = messages.filter(\.isInInbox)
        let dates = inbox.compactMap(\.expiresAt)
        return dates.count == inbox.count ? dates.max() : nil
    }
    public func participants(excluding own: Set<String>) -> String {
        var seen = Set<String>(), names: [String] = []
        for m in messages where seen.insert(m.from.email.lowercased()).inserted {
            names.append(own.contains(m.from.email.lowercased()) ? "Me" : m.from.display)
        }
        return names.joined(separator: ", ")
    }

    public static func group(_ all: [MessageRecord], in view: MailView, accountID: String?, matching search: String = "",
                             including found: Set<String> = []) -> [Conversation] {
        let words = search.lowercased().split(separator: " ").map(String.init)
        var threads: [String: [MessageRecord]] = [:]
        var hits: [String: [MessageRecord]] = [:]
        let showsHidden = view == .junk || view == .trash
        for m in all where accountID == nil || m.accountID == accountID {
            // In Trash, show what's in the Trash; elsewhere, leave it out of the conversation.
            guard showsHidden ? view.contains(m) : !m.isHidden else { continue }
            let key = m.accountID + "|" + m.threadKey
            threads[key, default: []].append(m)
            guard view.contains(m) else { continue }
            if !words.isEmpty, !found.contains(m.id) {
                let hay = "\(m.subject) \(m.from.name) \(m.from.email) \(m.to.map(\.full).joined(separator: " ")) \(m.snippet)".lowercased()
                guard words.allSatisfy(hay.contains) else { continue }
            }
            hits[key, default: []].append(m)
        }
        return hits.map { key, matching in
            Conversation(id: key, accountID: matching[0].accountID,
                         messages: threads[key]!.sorted { $0.received < $1.received },
                         matching: matching.sorted { $0.received < $1.received })
        }
        .sorted { ($0.arrived, $0.id) > ($1.arrived, $1.id) }
    }
}
