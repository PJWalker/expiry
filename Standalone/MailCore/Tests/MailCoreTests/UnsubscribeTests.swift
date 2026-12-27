import XCTest
@testable import MailCore

final class UnsubscribeTests: XCTestCase {
    func ways(_ headers: String) -> [Unsubscribe] { Unsubscribe.ways(MIMEPart.parse(Data("From: a@example.com\r\n\(headers)\r\n\r\nx".utf8))) }
    let page = URL(string: "https://example.com/u?id=1")!

    func testOneClickComesFirst() {
        XCTAssertEqual(ways("List-Unsubscribe: <mailto:leave@example.com?subject=stop%20it>,\r\n <https://example.com/\r\n u?id=1>\r\nList-Unsubscribe-Post: List-Unsubscribe=One-Click"),
                       [.request(page), .mail(to: "leave@example.com", subject: "stop it", body: ""), .page(page)])
    }

    func testWithoutThePostHeaderNothingIsRequested() {
        XCTAssertEqual(ways("List-Unsubscribe: <https://example.com/u?id=1>"), [.page(page)])
        XCTAssertEqual(ways("List-Unsubscribe: <mailto:leave@example.com>"), [.mail(to: "leave@example.com", subject: "Unsubscribe", body: "")])
        XCTAssertEqual(ways("Subject: hi"), [])
    }

    func testUnsafeAddressesArentRequested() {
        let post = "\r\nList-Unsubscribe-Post: List-Unsubscribe=One-Click"
        for url in ["http://example.com/u", "https://192.168.1.1/reboot", "https://router/reboot", "https://[::1]/", "https://nas.local/x"] {
            XCTAssertFalse(ways("List-Unsubscribe: <\(url)>" + post).contains { if case .request = $0 { true } else { false } }, url)
        }
        XCTAssertEqual(ways("List-Unsubscribe: <javascript:alert(1)>, <file:///etc/hosts>, <mailto:nobody>" + post), [])
    }

    func testRequest() {
        let r = Unsubscribe.request(for: page)
        XCTAssertEqual(r.httpMethod, "POST")
        XCTAssertEqual(r.httpBody, Data("List-Unsubscribe=One-Click".utf8))
    }

    func testSignInHelpIsRecognised() {
        func isHelp(_ subject: String, _ body: String) -> Bool {
            let m = MessageRecord(accountID: "a", mailbox: "INBOX", uid: 1, messageID: "1", from: Address(email: "noreply@example.com"), subject: subject, received: Date(), labels: [])
            return BuiltInRules(m, part: MIMEPart.parse(Data("Subject: \(subject)\r\n\r\n\(body)".utf8))).isSignInHelp
        }
        XCTAssertTrue(isHelp("Your sign-in code", "Your code is 482913. It expires in ten minutes."))
        XCTAssertFalse(isHelp("Your parcel is out for delivery", "It arrives today."))
    }
}
