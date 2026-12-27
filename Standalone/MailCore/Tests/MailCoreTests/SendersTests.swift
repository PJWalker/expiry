import XCTest
@testable import MailCore

final class SendersTests: XCTestCase {
    func testInitials() {
        func i(_ name: String, _ email: String = "x@y.com") -> String { SenderIdentity.initials(Address(name: name, email: email)) }
        XCTAssertEqual(i("Maya Chen"), "MC")
        XCTAssertEqual(i("Ana de la Cruz"), "AC")
        XCTAssertEqual(i("\"City\" (Tickets)"), "CT")
        XCTAssertEqual(i("Bank"), "B")
        XCTAssertEqual(i("Élodie"), "É")
        XCTAssertEqual(i("", "no-reply@shop.com"), "N")
    }

    func testColorsStayTheSame() {
        XCTAssertEqual(SenderIdentity.colorIndex("Maya@example.org", of: 10), SenderIdentity.colorIndex("maya@example.org", of: 10))
        XCTAssertEqual(SenderIdentity.colorIndex("a", of: 1000), 220)   // FNV-1a of "a" is 0xe40c292c
    }

    func testOrganisations() {
        XCTAssertEqual(SenderIdentity.organisation("a@mail.u12345.Shop.com"), "shop.com")
        XCTAssertEqual(SenderIdentity.organisation("a@news.shop.co.uk"), "shop.co.uk")
        XCTAssertEqual(SenderIdentity.organisation("a@shop.com.au"), "shop.com.au")
        XCTAssertEqual(SenderIdentity.organisation("a@shop.de"), "shop.de")
        for none in ["a@gmail.com", "a@yahoo.co.uk", "a@hotmail.fr", "a@icloud.com", "a@name.substack.com", "a@co.uk", "a@127.0.0.1", "a@printer.local", "a@localhost", "shop.com", "a@[10.0.0.1]"] {
            XCTAssertNil(SenderIdentity.organisation(none), none)
        }
    }

    func testIconsInAPage() {
        let html = """
        <LINK rel="shortcut icon" href="/tiny.ico"><link rel=icon sizes=192x192 href=big.png>
        <link href='https://cdn.shop.com/touch.png?a=1&amp;b=2' rel='apple-touch-icon' sizes='180x180'>
        <link rel="stylesheet" href="x.css"><link rel="mask-icon" href="mask.svg"><link rel="icon" href="http://shop.com/plain.png" sizes="512x512">
        """
        XCTAssertEqual(SiteIcon.candidates(html: html, page: URL(string: "https://www.shop.com/en/")!).map(\.absoluteString), [
            "https://cdn.shop.com/touch.png?a=1&b=2", "https://www.shop.com/en/big.png", "https://www.shop.com/apple-touch-icon.png",
            "https://www.shop.com/tiny.ico", "https://www.shop.com/favicon.ico"])
    }

    func testBIMI() {
        XCTAssertEqual(SiteIcon.bimiLogo("v=BIMI1; l=https://shop.com/logo.svg; a=https://shop.com/vmc.pem")?.absoluteString, "https://shop.com/logo.svg")
        XCTAssertNil(SiteIcon.bimiLogo("v=BIMI1; l=; a=;"))
        XCTAssertNil(SiteIcon.bimiLogo("v=BIMI1; l=http://shop.com/logo.svg"))
        XCTAssertNil(SiteIcon.bimiLogo("v=spf1 -all"))
    }
}
