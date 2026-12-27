import Foundation
import MailCore

/// Made-up mail for `--demo`, which shows the app without any account.
enum DemoData {
    static func fill(_ store: MailStore) {
        var g = Account(label: "Gmail", address: Address(name: "Sam Rivera", email: "sam@example.com"), username: "sam",
                        imap: .init(host: "localhost", port: 1, security: .none), smtp: .init(host: "localhost", port: 1, security: .none))
        g.id = "demo-gmail"
        var w = g
        w.id = "demo-imap"; w.label = "Work"; w.address = Address(name: "Sam Rivera", email: "sam@work.example")
        store.saveAccount(g)
        store.saveAccount(w)
        let all = MailboxInfo(path: "[Gmail]/All Mail", role: .all), inbox = MailboxInfo(path: "INBOX", role: .inbox)
        store.updateState(g.id) {
            $0.isGmail = true
            $0.mailboxes = [all, .init(path: "[Gmail]/Trash", role: .trash), .init(path: "[Gmail]/Spam", role: .junk),
                            .init(path: "Family"), .init(path: "Receipts"), .init(path: "Travel"), .init(path: "Travel/Lisbon")]
        }
        store.updateState(w.id) {
            $0.mailboxes = [inbox, .init(path: "Archive", role: .archive), .init(path: "Trash", role: .trash), .init(path: "Clients")]
        }

        var uid: UInt32 = 0
        @discardableResult
        func add(_ account: Account, _ from: String, _ subject: String, _ body: String, hours: Double, thread: String? = nil, labels: [String] = ["\\Inbox"],
                 seen: Bool = true, html: Bool = false, list: Bool = false, type: String? = nil, _ category: Expiry.Category? = nil, days: Double = 0, reason: String = "") -> String {
            uid += 1
            let received = Date().addingTimeInterval(-hours * 3600)
            let raw = "From: \(from)\r\nTo: \(account.address.full)\r\nSubject: \(subject)\r\nMessage-ID: <\(uid)@demo.example>\r\n\(list ? "List-Unsubscribe: <https://fold.example/leave>\r\nList-Unsubscribe-Post: List-Unsubscribe=One-Click\r\n" : "")Content-Type: \(type ?? "text/\(html ? "html" : "plain"); charset=utf-8")\r\n\r\n\(body)"
            let gmail = account.id == g.id
            var f = FetchedMessage(uid: uid, flags: seen ? ["\\seen"] : [], internalDate: received, size: raw.utf8.count, body: Data(raw.utf8))
            f.gmailThreadID = gmail ? thread ?? "\(uid)" : nil
            f.gmailLabels = gmail ? labels : nil
            let id = store.insert([f], accountID: account.id, mailbox: gmail ? all : inbox)[0].id
            if let category {
                store.update(where: { $0.id == id }) {
                    var e = Expiry()
                    e.set(category, source: .model, received: received, until: Date().addingTimeInterval(days * 86_400))
                    e.reason = reason
                    $0.expiry = e
                }
            }
            return id
        }

        add(g, "Maya Chen <maya@example.org>", "Dinner on Saturday?", "Hi Sam,\n\nAre you free on Saturday evening? We were thinking of trying the new place by the river, around seven.\n\nMaya", hours: 27, thread: "t1", labels: ["\\Inbox", "Family"])
        add(g, "Sam Rivera <sam@example.com>", "Re: Dinner on Saturday?", "Sounds lovely. Can we make it half past?", hours: 25, thread: "t1", labels: ["\\Sent"])
        add(g, "Maya Chen <maya@example.org>", "Re: Dinner on Saturday?", "Half past seven works. Could you bring the photos from Lisbon? And let me know if Alex is coming, so I can book the right table.\n\nMaya", hours: 0.4, thread: "t1", labels: ["\\Inbox", "Family"], seen: false, .needsAttention, reason: "A person is waiting for a reply.")
        add(g, "Parcel Post <noreply@parcels.example>", "Your parcel is out for delivery", "Good news. Your parcel arrives today between 13:00 and 15:00.", hours: 3, seen: false, .fleeting, reason: "A delivery update that matters only today.")
        add(g, "City Hall Tickets <tickets@cityhall.example>", "Your tickets: The Night Ferry, Friday 20:00", "<div style=\"padding:20px\"><h2 style=\"margin:0 0 8px\">The Night Ferry</h2><p>Doors open at 19:15. Show this email at the entrance.</p><p><b>Row F, seats 11 and 12</b></p><img src=\"https://cityhall.example/seat.png\"></div>", hours: 6, labels: ["\\Inbox", "Receipts"], html: true, .dated, days: 4, reason: "Tickets for a concert, useful until it is over.")
        add(w, "Priya Nair <priya@work.example>", "Contract draft, comments by Thursday", "Hi Sam,\n\nThe revised contract is ready. Could you send me your comments by Thursday?\n\nThanks,\nPriya", hours: 8, .needsAttention, reason: "Asks for comments by a deadline.")
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyyMMdd'T'100000"
        let day = stamp.string(from: Date().addingTimeInterval(3 * 86_400))
        add(w, "Priya Nair <priya@work.example>", "Invitation: Contract review", """
        --part\r\nContent-Type: text/plain; charset=utf-8\r\n\r\nLet's go through the comments together. The agenda is attached.\r
        --part\r\nContent-Type: text/calendar; charset=utf-8; method=REQUEST\r\n\r
        BEGIN:VCALENDAR\r\nMETHOD:REQUEST\r\nBEGIN:VEVENT\r\nUID:review@demo.example\r\nORGANIZER;CN=Priya Nair:mailto:priya@work.example\r
        ATTENDEE;CN=Sam Rivera;PARTSTAT=NEEDS-ACTION:mailto:sam@work.example\r\nDTSTART:\(day)\r\nDURATION:PT45M\r
        SUMMARY:Contract review\r\nLOCATION:Room 4\r\nEND:VEVENT\r\nEND:VCALENDAR\r
        --part\r\nContent-Type: text/plain; charset=utf-8; name="Agenda.txt"\r\nContent-Disposition: attachment; filename="Agenda.txt"\r\n\r
        1. Comments so far\r\n2. Payment terms\r\n3. Next steps\r
        --part\r\nContent-Type: text/csv; charset=utf-8\r\nContent-Disposition: attachment; filename="Milestones.csv"\r\n\r
        Milestone,Date\r\nDraft,12 January\r\nSigned,30 January\r
        --part--\r

        """, hours: 5, seen: false, type: "multipart/mixed; boundary=part", .dated, days: 3, reason: "Has a calendar event.")
        let flagged = add(w, "Building Office <office@building.example>", "Boiler inspection next week", "The annual inspection is next Tuesday. Please leave access to the cupboard in the hall.", hours: 20)
        add(g, "The Weekly Fold <hello@fold.example>", "Ten paper planes that really fly", "This week: ten designs, one sheet of paper each, and a glider that stays up for twelve seconds.", hours: 15, list: true, .fleeting, reason: "A newsletter with nothing to act on.")
        for (i, subject) in ["A kite from a single sheet", "Folding maps back the way they came", "Paper boats, tested in the rain", "The crane, step by step", "Which paper folds best?"].enumerated() {
            add(g, "The Weekly Fold <hello@fold.example>", subject, "This week we fold, unfold and fold again, with notes from readers who tried it at home and a short list of the paper they liked best. There is a printable sheet at the end, and a slower version for anyone who is new to this. Next week: something that floats, something that flies and something that does neither but looks good on a shelf.", hours: 40 + Double(i) * 24, list: true, .needsAttention)
        }
        add(g, "Parcel Post <noreply@parcels.example>", "We have your parcel", "Your parcel has reached our depot. We will tell you when it is on its way.", hours: 26, .needsAttention)
        add(g, "Bank <alerts@bank.example>", "Your sign-in code", "Your code is 000000. It expires in ten minutes.", hours: 21, .fleeting, reason: "A one-time code.")
        let bill = add(g, "Hill Energy <billing@energy.example>", "Your December bill is ready", "Your bill for December is ready. It is due on 9 January.", hours: 30, labels: ["\\Inbox", "Receipts"], .needsAttention, reason: "A bill that needs paying.")
        let old = add(g, "Photo Cloud <news@photos.example>", "Your memories from this week", "Look back at this week in other years.", hours: 50, .fleeting, reason: "An automated reminder.")
        let past = (1...3).map { n in
            add(g, "The Weekly Fold <hello@fold.example>", "Back issue \(n)", "One sheet of paper and a quiet evening.", hours: 200 + Double(n) * 168, list: true, .fleeting, reason: "A newsletter with nothing to act on.")
        }
        let later = add(w, "Travel Desk <desk@work.example>", "Choose your seat for March", "Seats for the March trip can be chosen from Monday.", hours: 28, .needsAttention, reason: "Asks you to choose a seat.")
        store.setSnooze([later], SnoozeTime.choices().last?.date)
        store.archive(past, expiredAt: Date().addingTimeInterval(-90_000))
        store.setFlagged([flagged], true)
        store.setDue([bill], Calendar.current.date(byAdding: .day, value: 5, to: Calendar.current.startOfDay(for: .now)))
        store.archive([old], expiredAt: Date().addingTimeInterval(-3600))
        store.finishOps(store.ops(for: g.id).map(\.seq) + store.ops(for: w.id).map(\.seq))
    }
}
