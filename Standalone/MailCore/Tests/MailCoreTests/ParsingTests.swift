import XCTest
@testable import MailCore

final class ParsingTests: XCTestCase {
    private func parse(_ s: String) throws -> IMAPResponse { try IMAPParser.parse([UInt8](s.utf8)) }

    func testLiteralSpansLines() throws {
        let raw = [UInt8]("* 1 FETCH (UID 7 BODY[]<0> {11}\r\nab)\r\n\"(\r\n\r\n FLAGS (\\Seen))\r\n* 2 EXISTS\r\n".utf8)
        let n = try XCTUnwrap(IMAPParser.responseLength(in: raw))
        guard case .data(let v) = try IMAPParser.parse(Array(raw[0..<n])) else { return XCTFail() }
        let m = try XCTUnwrap(IMAPClient.fetched(v))
        XCTAssertEqual(m.uid, 7)
        XCTAssertEqual(m.body, Data("ab)\r\n\"(\r\n\r\n".utf8))
        XCTAssertEqual(m.flags, ["\\seen"])
        XCTAssertNil(IMAPParser.responseLength(in: Array(raw[0..<40])))
    }

    func testStatusTextIsNotTokenised() throws {
        XCTAssertEqual(try parse("A3 OK [COPYUID 5 1:2 8:9] Done (\"odd\r\n"),
                       .status(tag: "A3", status: "OK", code: "COPYUID 5 1:2 8:9", text: "Done (\"odd"))
    }

    func testGmailLabels() throws {
        guard case .data(let v) = try parse("* 1 FETCH (X-GM-LABELS (\\Inbox \"Muy Importante\" \"&AOk-t&AOk-\") X-GM-THRID 12 UID 3)\r\n") else { return XCTFail() }
        let m = try XCTUnwrap(IMAPClient.fetched(v))
        XCTAssertEqual(m.gmailLabels, ["\\Inbox", "Muy Importante", "été"])
        XCTAssertEqual(m.gmailThreadID, "12")
    }

    func testUIDSets() {
        XCTAssertEqual(UIDSet.encode([5, 1, 2, 3, 9]), "1:3,5,9")
        XCTAssertEqual(UIDSet.decode("1:3,5,9"), [1, 2, 3, 5, 9])
    }

    func testModifiedUTF7() {
        for s in ["Plain", "A&B", "Entwürfe", "日本語/台北", "🎟 Tickets"] {
            XCTAssertEqual(ModifiedUTF7.decode(ModifiedUTF7.encode(s)), s)
        }
        XCTAssertEqual(ModifiedUTF7.encode("A&B"), "A&-B")
        XCTAssertEqual(ModifiedUTF7.encode("Entwürfe"), "Entw&APw-rfe")
    }

    func testQuotingRemovesLineBreaks() {
        XCTAssertEqual(IMAPClient.quote("a\"b\\c\r\nX LOGOUT"), "\"a\\\"b\\\\cX LOGOUT\"")
    }

    func testEncodedWords() {
        XCTAssertEqual(EncodedWord.decode("=?UTF-8?Q?Caf=C3=A9_=E2=98?= =?UTF-8?Q?=95?= today"), "Café ☕ today")
        XCTAssertEqual(EncodedWord.decode("=?iso-8859-1?B?6Q==?= x"), "é x")
        let long = "Ünïcödé subject that is long enough to need several encoded words 🎉🎉🎉"
        XCTAssertEqual(EncodedWord.decode(EncodedWord.encode(long).replacingOccurrences(of: "\r\n", with: "")), long)
    }

    func testAddresses() {
        let list = Address.parseList("\"Doe, Jane\" <jane@example.com>, bob@example.com (Bob), Team: a@example.com, b@example.com;")
        XCTAssertEqual(list.map(\.email), ["jane@example.com", "bob@example.com", "a@example.com", "b@example.com"])
        XCTAssertEqual(list[0].name, "Doe, Jane")
        XCTAssertEqual(Address.parseList(list[0].full), [list[0]])
        XCTAssertFalse(Address(email: "x@example.com>\r\nRCPT TO:<y@example.com").isValid)
    }

    func testMultipart() {
        let raw = """
        Subject: Hi\r
        Content-Type: multipart/mixed; boundary="b1"\r
        \r
        --b1\r
        Content-Type: multipart/alternative; boundary=b2\r
        \r
        --b2\r
        Content-Type: text/plain; charset=utf-8\r
        Content-Transfer-Encoding: quoted-printable\r
        \r
        Hello =F0=9F=8E=89 wor=\r
        ld\r
        --b2\r
        Content-Type: text/html\r
        \r
        <p>Hello</p>\r
        --b2--\r
        --b1\r
        Content-Type: application/pdf; name="x.pdf"\r
        Content-Disposition: attachment; filename*=utf-8''caf%C3%A9.pdf\r
        Content-Transfer-Encoding: base64\r
        \r
        SGk=\r
        --b1--\r

        """
        let c = MIMEPart.parse(Data(raw.utf8)).content
        XCTAssertEqual(c.plain, "Hello 🎉 world")
        XCTAssertEqual(c.html, "<p>Hello</p>")
        XCTAssertEqual(c.attachments.map(\.filename), ["café.pdf"])
        XCTAssertEqual(c.attachments.first?.decoded, Data("Hi".utf8))
    }

    func testHTMLToText() {
        XCTAssertEqual(PlainText.extract(MIMEPart.parse(Data("Content-Type: text/html\r\n\r\n<style>p{}</style><p>Tom &amp; J&#233;r&ocirc;me</p><p>Hi</p><style>cut".utf8))),
                       "Tom & Jér&ocirc;me\nHi")
    }

    func testSnippetIsOneLine() {
        XCTAssertEqual(PlainText.snippet("Hi Sam,\n\n\u{200B}\u{034F} \u{FEFF}Here is\r\n the draft."), "Hi Sam, Here is the draft.")
    }

    func testOutgoingRoundTrip() {
        var m = OutgoingMessage(from: Address(name: "Zoë", email: "zoe@example.com"))
        m.to = [Address(name: "Doe, Jane", email: "jane@example.com")]
        m.bcc = [Address(email: "secret@example.com")]
        m.subject = "Naïve\r\nBcc: evil@example.com"
        m.body = "Line one\n.dot\n🎟"
        m.attachments = [.init(name: "né.txt", type: "text/plain", data: Data("hi".utf8))]
        let raw = m.encoded()
        XCTAssertFalse(String(decoding: raw, as: UTF8.self).contains("secret@"))
        let p = MIMEPart.parse(raw)
        XCTAssertNil(p.header("Bcc"))
        XCTAssertEqual(EncodedWord.decode(p.header("Subject")!), "Naïve Bcc: evil@example.com")
        XCTAssertEqual(Address.parseList(p.header("To")!), m.to)
        XCTAssertEqual(p.content.plain, "Line one\r\n.dot\r\n🎟\r\n")
        XCTAssertEqual(p.content.attachments.first?.filename, "né.txt")
        XCTAssertNotNil(MailDates.header(p.header("Date")!))
    }

    func testDotStuffing() {
        XCTAssertEqual(SMTPClient.stuffed(Data(".a\r\n..b\r\nc".utf8)), Data("..a\r\n...b\r\nc\r\n.\r\n".utf8))
    }
}
