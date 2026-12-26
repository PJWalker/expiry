import XCTest
@testable import MailCore

/// All mail here is made up.
final class SignalsTests: XCTestCase {
    var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Australia/Sydney")!
        return c
    }()
    let bulk = "List-Unsubscribe: <https://example.com/u>\r\n"

    func day(_ s: String) -> Date {
        let n = s.split(separator: "-").map { Int($0)! }
        return calendar.date(from: DateComponents(year: n[0], month: n[1], day: n[2]))!
    }

    /// "keep", "1 day", a date, or "model". Received on Tuesday 2 March 2027.
    func judge(_ subject: String, _ body: String = "Hello.", from: String = "noreply@example.com", headers: String = "",
               type: String = "text/plain", mine: Bool = false, known: Bool = false, attachments: Bool = false) -> String {
        let raw = "From: \(from)\r\nSubject: x\r\n\(headers)Content-Type: \(type); charset=utf-8\r\n\r\n\(body)"
        var m = MessageRecord(accountID: "a", mailbox: "INBOX", uid: 1, messageID: "1", from: Address.parseList(from)[0], subject: subject,
                              received: day("2027-03-02").addingTimeInterval(10 * 3600), labels: [Label.inbox])
        m.hasAttachments = attachments
        switch BuiltInRules(m, part: MIMEPart.parse(Data(raw.utf8)), calendar: calendar).judge(inOwnConversation: mine, isCorrespondent: known) {
        case .deferred: return "model"
        case .decided(let a):
            guard let until = a.until else { return a.category == .fleeting ? "1 day" : "keep" }
            let c = calendar.dateComponents([.year, .month, .day], from: until)
            return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
        }
    }

    func testPeopleAreKept() {
        XCTAssertEqual(judge("Re: lunch", "See you on 5 March", from: "sam@example.org", mine: true), "keep")
        XCTAssertEqual(judge("50% off sale", from: "sam@example.org", known: true), "keep")
        XCTAssertEqual(judge("Quick question", from: "stranger@example.org"), "model")
        XCTAssertEqual(judge("We got your message", from: "help@example.org", headers: "Auto-Submitted: auto-replied\r\n", mine: true), "model")
        XCTAssertEqual(judge("March news", from: "news@example.org", headers: bulk, known: true), "model")
    }

    func testBookings() {
        XCTAssertEqual(judge("Appointment confirmed - Tue 09/03/27 at 9:40AM"), "2027-03-09")
        XCTAssertEqual(judge("Your appointment details", "You must attend on Friday, 26/03/2027.\nTime: 1:00 PM"), "2027-03-26")
        XCTAssertEqual(judge("Your booking confirmation", "The Night Ferry, 8:15PM, Friday 5 March. Transaction date: 2 March 2027"), "2027-03-05")
        XCTAssertEqual(judge("Order confirmation for Kite Night (Order: AB12)", "Tue, 20 Apr 2027, 7pm - 8:30pm\nAdd to calendar\nOrder date 2nd Mar 2027"), "2027-04-20")
        XCTAssertEqual(judge("Your appointment is tomorrow", from: "clinic@example.com"), "2027-03-03")
        XCTAssertEqual(judge("Your reservation", "Check-in: 30 April 2027. Check-out: 2 May 2027. Free cancellation until 20 April 2027."), "2027-05-02")
        XCTAssertEqual(judge("Your tickets", "View your tickets online."), "model", "no date")
        XCTAssertEqual(judge("Your tickets", "Booked 2 March 2027 at 10:00"), "model", "an order date is not the event")
        XCTAssertEqual(judge("[Ticket #4411] Printer", "We will call on 5 March."), "model", "a support ticket")
        XCTAssertEqual(judge("Appointment confirmed - Wed 02/03/27 at 2:00PM"), "model", "that's a Tuesday")
        XCTAssertEqual(judge("Your appointment", "On 05/04/27"), "model", "April or May?")
    }

    func testCalendarEvents() {
        func ics(_ s: String) -> String {
            judge("Invitation", "BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\n\(s)\r\nEND:VEVENT\r\nEND:VCALENDAR", type: "text/calendar")
        }
        XCTAssertEqual(ics("DTSTART;TZID=Australia/Sydney:20270310T090000\r\nDTEND;TZID=Australia/Sydney:20270310T100000"), "2027-03-10")
        XCTAssertEqual(ics("DTSTART:20270310T200000Z\r\nDTEND:20270310T210000Z"), "2027-03-11", "the next morning in Sydney")
        XCTAssertEqual(ics("DTSTART;VALUE=DATE:20270310\r\nDTEND;VALUE=DATE:20270312"), "2027-03-11", "the end is exclusive")
        XCTAssertEqual(ics("DTSTART:20270310T090000\r\nRRULE:FREQ=WEEKLY"), "model")
        XCTAssertEqual(ics("DTSTART:20270110T090000"), "model", "over already")
    }

    func testMoney() {
        XCTAssertEqual(judge("Your invoice is available", "$12.40 due March 15, 2027"), "keep")
        XCTAssertEqual(judge("Your invoice is available", "$0.00 due March 15, 2027"), "model")
        XCTAssertEqual(judge("Your repayment is due tomorrow", "Your repayment of $80.00 is due tomorrow, 3 Mar 2027."), "keep")
        XCTAssertEqual(judge("Your upcoming payment", "Date: 2 March 2027. $40 will be deducted on 09 March 2027."), "2027-03-09")
        XCTAssertEqual(judge("Your subscription", "Your plan renews on 12 March 2027 for $9."), "2027-03-12")
        XCTAssertEqual(judge("Your payment failed", "$9 will be charged again on 9 March 2027"), "keep")
        XCTAssertEqual(judge("Your tax invoice", "Total $20.00. Thank you for your purchase."), "model")
    }

    func testActionAndSecurity() {
        XCTAssertEqual(judge("Sam, your action is required to claim"), "keep")
        XCTAssertEqual(judge("We had a problem billing your account"), "keep")
        XCTAssertEqual(judge("Security alert"), "keep")
        XCTAssertEqual(judge("A personal access token has been added to your account"), "keep")
        XCTAssertEqual(judge("Simple ways to keep your account secure", headers: bulk), "model")
    }

    func testFleeting() {
        XCTAssertEqual(judge("Email verification", "Your verification token is: 481530"), "1 day")
        XCTAssertEqual(judge("Your booking", "Your security code is 481530"), "model", "may be needed at the door")
        XCTAssertEqual(judge("Password reset", "This link will expire in 24 hours."), "1 day")
        XCTAssertEqual(judge("Password reset", "This link will expire in 30 days."), "model")
        XCTAssertEqual(judge("Your parcel is out for delivery"), "1 day")
        XCTAssertEqual(judge("Your parcel could not be delivered"), "model")
        XCTAssertEqual(judge("Your order is ready to collect"), "model")
        XCTAssertEqual(judge("Your order (#1) is waiting for your review!"), "1 day")
        XCTAssertEqual(judge("Important, review your account"), "model")
        XCTAssertEqual(judge("Your parcel is out for delivery", attachments: true), "model", "documents are never fleeting")
    }

    func testBulkNeedsEvidence() {
        XCTAssertEqual(judge("How we fold a better glider", headers: bulk), "model")
        XCTAssertEqual(judge("Spring show – Friday 19 March 2027", headers: bulk), "2027-03-19")
        XCTAssertEqual(judge("Paper Plane Weekend, Lisbon, 5-7 May 2027", headers: bulk), "2027-05-07")
        XCTAssertEqual(judge("20% off until 9 March", headers: bulk), "2027-03-09")
        XCTAssertEqual(judge("20% off ends tonight", headers: bulk), "2027-03-02")
        XCTAssertEqual(judge("20% off everything", headers: bulk), "1 day")
        XCTAssertEqual(judge("Try our new tool today", headers: bulk), "model")
        XCTAssertEqual(judge("20% off everything"), "model", "no sign of a mailing list")
        XCTAssertEqual(judge("What readers made of our offer", headers: bulk), "model")
        XCTAssertEqual(judge("Your domain expires on 9 March", headers: bulk), "model")
        XCTAssertEqual(judge("Changes to our terms from 5 April", headers: bulk), "model")
        XCTAssertEqual(judge("Something new to fold", headers: bulk), "model")
    }

    func testDates() {
        func dates(_ s: String) -> Set<Date> { FoundDates(in: s, received: day("2027-12-28"), calendar: calendar).days }
        XCTAssertEqual(dates("see you 3 January"), [day("2028-01-03")], "the coming one")
        XCTAssertEqual(dates("sent 20 December"), [day("2027-12-20")], "only just past")
        XCTAssertEqual(dates("25 December 14:00, Jan 3rd 2028 and 2028-02-01"), [day("2027-12-25"), day("2028-01-03"), day("2028-02-01")])
        XCTAssertEqual(dates("version 3.12, 31 February, may 5 people come, 5 may"), [])
    }

    func testFactsForTheModel() {
        let m = MessageRecord(accountID: "a", mailbox: "INBOX", uid: 1, messageID: "1", from: Address(email: "noreply@example.com"),
                              subject: "News for 9 March", received: day("2027-03-02"), labels: [Label.inbox])
        guard case .deferred(let facts) = BuiltInRules(m, part: nil, calendar: calendar).judge() else { return XCTFail() }
        XCTAssertEqual(facts, ["It was sent automatically.", "Dates it mentions: 2027-03-09."])
    }
}
