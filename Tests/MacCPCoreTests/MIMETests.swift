import XCTest
@testable import MacCPCore

final class MIMETests: XCTestCase {
    private func parse(_ text: String) -> MIMEContent {
        MIME.parse(Data(text.utf8))
    }

    func testPlainTextWithLFAndCRLFLineEndings() {
        XCTAssertEqual(parse("Subject: a\n\nhello\nworld").plain, "hello\nworld")
        XCTAssertEqual(parse("Subject: a\r\n\r\nhello\r\nworld").plain, "hello\r\nworld")
    }

    func testQuotedPrintableSoftBreaksAndMultibyte() {
        let content = parse("Content-Type: text/plain; charset=utf-8\nContent-Transfer-Encoding: quoted-printable\n\nna=C3=AFve =E2=82=AC5 line=\nbreak =3D sign")

        XCTAssertEqual(content.plain, "naïve €5 linebreak = sign")
    }

    func testBase64WithWrappedLinesAndLatin1Charset() {
        let bytes = Data([0x43, 0x61, 0x66, 0xE9])
        let encoded = bytes.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
        let content = parse("Content-Type: text/plain; charset=ISO-8859-1\nContent-Transfer-Encoding: base64\n\n\(encoded)")

        XCTAssertEqual(content.plain, "Café")
    }

    func testUnknownCharsetFallsBackWithoutCrashing() {
        let content = parse("Content-Type: text/plain; charset=x-nonsense\n\nplain ascii")

        XCTAssertEqual(content.plain, "plain ascii")
    }

    func testMultipartAlternativePrefersPlainAndKeepsHTMLAvailable() {
        let message = """
        Content-Type: multipart/alternative; boundary=b1

        --b1
        Content-Type: text/plain

        plain part
        --b1
        Content-Type: text/html

        <p>html part</p>
        --b1--
        """

        let content = parse(message)

        XCTAssertEqual(content.text, "plain part")
        XCTAssertEqual(content.source, "text/plain")
        XCTAssertEqual(content.html, "<p>html part</p>")
    }

    func testHTMLOnlyFallsBackToConvertedText() {
        let content = parse("Content-Type: text/html\n\n<div>Hello&nbsp;<b>there</b></div><script>alert(1)</script>")

        XCTAssertEqual(content.source, "text/html")
        XCTAssertEqual(content.text, "Hello there")
    }

    func testNestedMultipartAndAttachmentsAreListedNotInlined() {
        let message = """
        Content-Type: multipart/mixed; boundary="outer"

        --outer
        Content-Type: multipart/related; boundary="inner"

        --inner
        Content-Type: text/plain

        body text
        --inner
        Content-Type: image/png; name="logo.png"
        Content-Transfer-Encoding: base64

        iVBORw0KGgo=
        --inner--
        --outer
        Content-Type: application/zip
        Content-Disposition: attachment; filename="data.zip"

        UEsDBA==
        --outer
        Content-Type: message/rfc822

        Subject: forwarded
        --outer--
        """

        let content = parse(message)

        XCTAssertEqual(content.plain, "body text")
        XCTAssertEqual(content.attachments, ["logo.png", "data.zip", "message/rfc822"])
    }

    func testFoldedHeadersAndQuotedBoundaryParameters() {
        let message = "Content-Type: multipart/alternative;\n boundary=\"fold:ed\"\n\n--fold:ed\nContent-Type: text/plain\n\nfolded ok\n--fold:ed--"

        XCTAssertEqual(parse(message).plain, "folded ok")
    }

    func testMissingClosingBoundaryStillYieldsContent() {
        let content = parse("Content-Type: multipart/mixed; boundary=zz\n\n--zz\nContent-Type: text/plain\n\ntruncated message")

        XCTAssertEqual(content.plain, "truncated message")
    }

    func testMalformedInputNeverCrashes() {
        for sample in ["", "\n\n", "no headers at all", "Content-Type: multipart/mixed\n\n--x\n", "Content-Type: multipart/mixed; boundary=\n\nbody", "Content-Transfer-Encoding: base64\n\n!!!notbase64!!!"] {
            _ = parse(sample)
        }
    }

    func testDeeplyNestedMultipartIsBounded() {
        var message = "x"

        for index in 0..<40 {
            message = "Content-Type: multipart/mixed; boundary=b\(index)\n\n--b\(index)\n\(message)\n--b\(index)--"
        }

        _ = parse(message)
    }

    func testEncodedWordsQAndBIncludingAdjacentWords() {
        XCTAssertEqual(MIME.decodeEncodedWords("=?UTF-8?B?RmFjdHVyYS5wZGY=?="), "Factura.pdf")
        XCTAssertEqual(MIME.decodeEncodedWords("=?ISO-8859-1?Q?Caf=E9_au_lait?="), "Café au lait")
        XCTAssertEqual(MIME.decodeEncodedWords("=?UTF-8?Q?Hello?= =?UTF-8?Q?_World?="), "Hello World")
        XCTAssertEqual(MIME.decodeEncodedWords("plain text"), "plain text")
        XCTAssertEqual(MIME.decodeEncodedWords("Re: =?UTF-8?Q?caf=C3=A9?= menu"), "Re: café menu")
    }

    func testHTMLEntitiesAndStructure() {
        let text = MIME.htmlToText("<html><head><title>t</title></head><body><h1>Title</h1><p>A &amp; B &lt;ok&gt; &#169; &#x20AC; &unknown;</p><ul><li>one</li><li>two</li></ul><!-- hidden --></body></html>")

        XCTAssertEqual(text, "Title\nA & B <ok> © € &unknown;\none\ntwo")
    }

    func testEmlxLengthPrefixIsHonouredAndTrailerIgnored() {
        let raw = MailFixture.emlx("Subject: x\n\nbody here")
        let message = EmlxLocator.rfc822(from: raw)

        XCTAssertEqual(MIME.parse(message).plain, "body here")
    }

    func testShardPaths() {
        XCTAssertEqual(EmlxLocator.shardPath(for: 1_097_683), "7/9/0/1")
        XCTAssertEqual(EmlxLocator.shardPath(for: 1000), "1")
        XCTAssertEqual(EmlxLocator.shardPath(for: 12_345), "2/1")
        XCTAssertEqual(EmlxLocator.shardPath(for: 999), "")
    }
}
