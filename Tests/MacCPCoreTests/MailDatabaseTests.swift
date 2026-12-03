import XCTest
@testable import MacCPCore

final class MailDatabaseTests: XCTestCase {
    private func ids(_ rows: [JSONValue]) -> [Int] {
        rows.compactMap { $0["id"]?.int }
    }

    func testMailboxesDecodePathsAndMapAccountNames() throws {
        let fixture = try MailFixture()
        let boxes = try fixture.database.mailboxes()
        let spam = boxes.first { $0.id == 2 }
        let other = boxes.first { $0.id == 4 }

        XCTAssertEqual(boxes.count, 5)
        XCTAssertEqual(spam?.path, "[Gmail]/Spam")
        XCTAssertEqual(spam?.account, "Work")
        XCTAssertEqual(other?.account, "account-bbbbbbbb")
        XCTAssertEqual(boxes.first { $0.id == 1 }?.unread, 2)
    }

    func testDefaultListIsInboxesOnlyNewestFirstWithoutDeleted() throws {
        let fixture = try MailFixture()
        var filter = MailFilter()
        filter.inboxOnly = true

        let rows = try fixture.database.messages(filter)

        XCTAssertEqual(ids(rows), [1004, 1000, 1001, 1007, 1008])
    }

    func testRowFieldsAreCompleteAndAccurate() throws {
        let fixture = try MailFixture()
        var filter = MailFilter()
        filter.mailboxID = 1
        filter.limit = 1

        let row = try fixture.database.messages(filter)[0]

        XCTAssertEqual(row["id"], 1000)
        XCTAssertEqual(row["subject"], "Invoice 42")
        XCTAssertEqual(row["from"], "Acme Billing <billing@acme.com>")
        XCTAssertEqual(row["read"], false)
        XCTAssertEqual(row["flagged"], true)
        XCTAssertEqual(row["account"], "Work")
        XCTAssertEqual(row["mailbox"], "INBOX")
        XCTAssertEqual(row["mailbox_id"], 1)
        XCTAssertEqual(row["preview"], "Please pay invoice 42 by Friday")
        XCTAssertNotNil(ISO8601DateFormatter().date(from: row["date"]?.string ?? ""))
    }

    func testSubjectPrefixIsPartOfSubjectAndSearchable() throws {
        let fixture = try MailFixture()
        var filter = MailFilter()
        filter.subject = "Re: Lunch"

        let rows = try fixture.database.messages(filter)

        XCTAssertEqual(ids(rows), [1001])
        XCTAssertEqual(rows[0]["subject"], "Re: Lunch")
    }

    func testUnreadSinceMailboxFiltersAndLimit() throws {
        let fixture = try MailFixture()
        var unread = MailFilter()
        unread.inboxOnly = true
        unread.unreadOnly = true

        XCTAssertEqual(ids(try fixture.database.messages(unread)), [1004, 1000])

        var recent = MailFilter()
        recent.since = Date().addingTimeInterval(-86_400 * 7)
        recent.subject = "invoice"

        XCTAssertEqual(ids(try fixture.database.messages(recent)), [1000])

        var wide = MailFilter()
        wide.subject = "invoice"

        XCTAssertEqual(ids(try fixture.database.messages(wide)), [1000, 1002])

        var one = MailFilter()
        one.limit = 1

        XCTAssertEqual(ids(try fixture.database.messages(one)), [1004])
    }

    func testSearchSkipsTrashSpamAndDeletedUnlessMailboxIsNamed() throws {
        let fixture = try MailFixture()
        var filter = MailFilter()
        filter.subject = "invoice"
        let all = ids(try fixture.database.messages(filter))

        XCTAssertFalse(all.contains(1006))

        filter.mailboxID = 5

        XCTAssertEqual(ids(try fixture.database.messages(filter)), [1006])

        var spam = MailFilter()
        spam.subject = "WIN"

        XCTAssertTrue(try fixture.database.messages(spam).isEmpty)

        spam.mailboxID = 2

        XCTAssertEqual(ids(try fixture.database.messages(spam)), [1003])

        var deleted = MailFilter()
        deleted.subject = "Deleted thing"
        deleted.mailboxID = 1

        XCTAssertTrue(try fixture.database.messages(deleted).isEmpty)
    }

    func testSenderAndPreviewSearch() throws {
        let fixture = try MailFixture()
        var byName = MailFilter()
        byName.sender = "acme billing"

        XCTAssertEqual(ids(try fixture.database.messages(byName)), [1000, 1002])

        var byAddress = MailFilter()
        byAddress.sender = "bob@"

        XCTAssertEqual(Set(ids(try fixture.database.messages(byAddress))), [1001, 1004, 1007, 1008])

        var preview = MailFilter()
        preview.preview = "noon?"

        XCTAssertEqual(ids(try fixture.database.messages(preview)), [1001])
    }

    func testLikeWildcardsAreLiteralAndInjectionIsInert() throws {
        let fixture = try MailFixture()
        var percent = MailFilter()
        percent.subject = "%"

        XCTAssertEqual(ids(try fixture.database.messages(percent)), [1007])

        var underscore = MailFilter()
        underscore.subject = "_"

        XCTAssertEqual(ids(try fixture.database.messages(underscore)), [1007])

        var hostile = MailFilter()
        hostile.subject = "x' OR '1'='1"
        hostile.sender = "'; DROP TABLE messages; --"

        XCTAssertTrue(try fixture.database.messages(hostile).isEmpty)
        XCTAssertEqual(Set(ids(try fixture.database.messages(MailFilter()))), [1000, 1001, 1002, 1004, 1007, 1008])
    }

    func testUnknownMailboxIsAnErrorNotEmptyResult() throws {
        let fixture = try MailFixture()
        var filter = MailFilter()
        filter.mailboxID = 999

        XCTAssertThrowsError(try fixture.database.messages(filter))
    }

    func testHiddenCharactersAreStrippedFromReturnedText() throws {
        let fixture = try MailFixture()
        var filter = MailFilter()
        filter.subject = "Mark"

        let row = try fixture.database.messages(filter)[0]

        XCTAssertEqual(row["subject"], "ZeroWidthMark")
    }

    func testReadMessageReturnsHeadersRecipientsDecodedBodyAndAttachments() throws {
        let fixture = try MailFixture()
        let message = try fixture.database.message(id: 1000, maxChars: 20_000)

        XCTAssertEqual(message["subject"], "Invoice 42")
        XCTAssertEqual(message["to"], ["Me <me@example.com>"])
        XCTAssertEqual(message["cc"], ["cc@example.com"])
        XCTAssertEqual(message["bodyAvailable"], true)
        XCTAssertEqual(message["bodySource"], "text/plain")
        XCTAssertEqual(message["attachments"], ["Factura.pdf"])
        XCTAssertEqual(message["partialDownload"], false)

        let body = message["body"]?.string ?? ""

        XCTAssertTrue(body.contains("Café total €120"), body)
        XCTAssertTrue(body.contains("This line is softwrapped."), body)
        XCTAssertFalse(body.contains("HTML version"), body)
        XCTAssertFalse(body.contains("JVBERi"), body)
    }

    func testReadMessageTruncatesAtMaxChars() throws {
        let fixture = try MailFixture()
        let message = try fixture.database.message(id: 1000, maxChars: 20)

        XCTAssertEqual(message["body"]?.string?.count, 20)
        XCTAssertEqual(message["truncated"], true)
        XCTAssertGreaterThan(message["bodyChars"]?.int ?? 0, 20)
    }

    func testHTMLOnlyMessageIsConvertedToReadableText() throws {
        let fixture = try MailFixture()
        let message = try fixture.database.message(id: 1001, maxChars: 20_000)
        let body = message["body"]?.string ?? ""

        XCTAssertEqual(message["bodySource"], "text/html")
        XCTAssertEqual(message["partialDownload"], true)
        XCTAssertTrue(body.contains("Lunch at Café noon & beyond"), body)
        XCTAssertTrue(body.contains("See you\nthere!"), body)
        XCTAssertFalse(body.contains("<"), body)
        XCTAssertFalse(body.contains("color:red"), body)
    }

    func testMessageFoundByWalkingWhenShardPathDiffersAndHiddenCharsStripped() throws {
        let fixture = try MailFixture()
        let message = try fixture.database.message(id: 1007, maxChars: 20_000)

        XCTAssertEqual(message["body"], "hiddentext found by walking")
    }

    func testMessageWithoutStoredBodyReportsThatClearly() throws {
        let fixture = try MailFixture()
        let message = try fixture.database.message(id: 1004, maxChars: 20_000)

        XCTAssertEqual(message["bodyAvailable"], false)
        XCTAssertEqual(message["bodySource"], "none")
        XCTAssertNotNil(message["note"]?.string)
        XCTAssertEqual(message["subject"], "Hello from B")
    }

    func testUnknownMessageIdIsAnError() throws {
        let fixture = try MailFixture()

        XCTAssertThrowsError(try fixture.database.message(id: 424_242, maxChars: 500))
    }

    func testToolsValidateArgumentsAndReturnJSON() async throws {
        let fixture = try MailFixture()
        let store = ConfigStore(config: Config())
        let tools = Registry.makeTools(runner: RecordingRunner(), confirmer: FixedConfirmer(.declined), config: store, mail: fixture.database, messages: MessagesDatabase(path: "/nonexistent"))
        let handler = MCPHandler(tools: tools, config: store, audit: AuditLog(url: nil))

        let list = try await call(handler, "mail_list_messages", "{}")
        let text = list["result"]?["content"]?.array?[0]["text"]?.string ?? ""
        let parsed = try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))

        XCTAssertEqual(list["result"]?["isError"], false)
        XCTAssertEqual(parsed["returned"], 5)

        let bad: [(String, String)] = [
            ("mail_list_messages", #"{"limit":0}"#),
            ("mail_list_messages", #"{"limit":201}"#),
            ("mail_list_messages", #"{"mailbox_id":"x"}"#),
            ("mail_list_messages", #"{"mailbox_id":999}"#),
            ("mail_search", #"{"field":"subject"}"#),
            ("mail_search", #"{"query":"a","field":"password"}"#),
            ("mail_read_message", "{}"),
            ("mail_read_message", #"{"id":0}"#),
            ("mail_read_message", #"{"id":"1000"}"#),
            ("mail_read_message", #"{"id":1000,"max_chars":5}"#),
            ("mail_read_message", #"{"id":424242}"#)
        ]

        for (tool, args) in bad {
            let response = try await call(handler, tool, args)

            XCTAssertEqual(response["result"]?["isError"], true, "\(tool) \(args)")
        }
    }

    func testMissingMailDatabaseGivesFullDiskAccessGuidance() async throws {
        let store = ConfigStore(config: Config())
        let missing = MailDatabase(indexPath: "/nonexistent/Envelope Index", root: "/nonexistent", accountsPath: nil)
        let tools = Registry.makeTools(runner: RecordingRunner(), confirmer: FixedConfirmer(.declined), config: store, mail: missing)
        let handler = MCPHandler(tools: tools, config: store, audit: AuditLog(url: nil))
        let response = try await call(handler, "mail_list_messages", "{}")

        XCTAssertEqual(response["result"]?["isError"], true)
        XCTAssertTrue(response["result"]?["content"]?.array?[0]["text"]?.string?.contains("Full Disk Access") ?? false)
    }
}
