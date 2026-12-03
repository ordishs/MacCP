import SQLite3
import XCTest
@testable import MacCPCore

final class MessagesTests: XCTestCase {
    private func typedstream(_ text: String) -> Data {
        var bytes: [UInt8] = [0x04, 0x0B] + Array("streamtyped".utf8) + [0x81, 0xE8, 0x03, 0x84, 0x01, 0x40, 0x84, 0x84, 0x84]
        bytes += Array("NSAttributedString".utf8) + [0x00, 0x84, 0x84]
        bytes += Array("NSObject".utf8) + [0x00, 0x85, 0x92, 0x84, 0x84, 0x84]
        bytes += Array("NSString".utf8)
        bytes += [0x01, 0x94, 0x84, 0x01, 0x2B]

        let utf8 = Array(text.utf8)

        if utf8.count < 0x80 {
            bytes.append(UInt8(utf8.count))
        } else {
            bytes += [0x81, UInt8(utf8.count & 0xFF), UInt8(utf8.count >> 8)]
        }

        bytes += utf8 + [0x86, 0x84, 0x02]

        return Data(bytes)
    }

    func testDecoderReadsShortAndLongStrings() {
        XCTAssertEqual(AttributedBodyDecoder.text(from: typedstream("Hi there")), "Hi there")

        let long = String(repeating: "é", count: 300)

        XCTAssertEqual(AttributedBodyDecoder.text(from: typedstream(long)), long)
    }

    func testDecoderRejectsGarbageAndTruncation() {
        XCTAssertNil(AttributedBodyDecoder.text(from: Data()))
        XCTAssertNil(AttributedBodyDecoder.text(from: Data("no marker here at all".utf8)))

        var truncated = typedstream("Hello world")
        truncated.removeLast(8)

        XCTAssertNil(AttributedBodyDecoder.text(from: truncated))
    }

    private func makeDatabase() throws -> (MessagesDatabase, URL) {
        let directory = try temporaryDirectory()
        let path = directory.appendingPathComponent("chat.db").path
        var db: OpaquePointer?

        XCTAssertEqual(sqlite3_open(path, &db), SQLITE_OK)

        let now = Date()
        let raw: (Double) -> Int64 = { MessagesDatabase.appleRaw(now.addingTimeInterval($0)) }

        let schema = """
        CREATE TABLE handle (ROWID INTEGER PRIMARY KEY, id TEXT);
        CREATE TABLE chat (ROWID INTEGER PRIMARY KEY, chat_identifier TEXT, display_name TEXT, service_name TEXT);
        CREATE TABLE message (ROWID INTEGER PRIMARY KEY, date INTEGER, is_from_me INTEGER, handle_id INTEGER, text TEXT, attributedBody BLOB, cache_has_attachments INTEGER DEFAULT 0);
        CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER);
        INSERT INTO handle VALUES (1, '+447700900001'), (2, 'friend@example.com');
        INSERT INTO chat VALUES (1, '+447700900001', NULL, 'iMessage'), (2, 'chat123', 'Family', 'iMessage');
        INSERT INTO message VALUES (1, \(raw(-3600)), 0, 1, 'plain text old', NULL, 0);
        INSERT INTO message VALUES (2, \(raw(-60)), 1, 1, 'sent by me', NULL, 0);
        INSERT INTO message VALUES (3, \(raw(-30)), 0, 2, NULL, X'\(typedstream("decoded from blob").map { String(format: "%02x", $0) }.joined())', 1);
        INSERT INTO message VALUES (4, \(raw(-200_000)), 0, 1, 'too old', NULL, 0);
        INSERT INTO chat_message_join VALUES (1, 1), (1, 2), (2, 3), (1, 4);
        """

        XCTAssertEqual(sqlite3_exec(db, schema, nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)

        return (MessagesDatabase(path: path), directory)
    }

    func testRecentMessagesAcrossChatsNewestFirstWithBlobDecodingAndWindow() throws {
        let (database, _) = try makeDatabase()
        let rows = try database.messages(chat: nil, since: Date().addingTimeInterval(-86_400), limit: 50)

        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows[0]["text"], "decoded from blob")
        XCTAssertEqual(rows[0]["from"], "friend@example.com")
        XCTAssertEqual(rows[0]["hasAttachment"], true)
        XCTAssertEqual(rows[1]["text"], "sent by me")
        XCTAssertEqual(rows[1]["from"], "me")
        XCTAssertEqual(rows[2]["text"], "plain text old")
        XCTAssertEqual(rows[2]["from"], "+447700900001")
    }

    func testFilterByChatAndLimit() throws {
        let (database, _) = try makeDatabase()
        let family = try database.messages(chat: "chat123", since: Date().addingTimeInterval(-86_400), limit: 50)
        let one = try database.messages(chat: "+447700900001", since: Date().addingTimeInterval(-86_400), limit: 1)

        XCTAssertEqual(family.count, 1)
        XCTAssertEqual(one.count, 1)
        XCTAssertEqual(one[0]["text"], "sent by me")
    }

    func testChatIdentifierIsBoundNotConcatenated() throws {
        let (database, _) = try makeDatabase()
        let rows = try database.messages(chat: "x' OR '1'='1", since: Date().addingTimeInterval(-86_400), limit: 50)

        XCTAssertTrue(rows.isEmpty)
    }

    func testChatListOrderedByLastActivity() throws {
        let (database, _) = try makeDatabase()
        let chats = try database.chats(limit: 10)

        XCTAssertEqual(chats.count, 2)
        XCTAssertEqual(chats[0]["chat"], "chat123")
        XCTAssertEqual(chats[0]["name"], "Family")
        XCTAssertEqual(chats[1]["chat"], "+447700900001")
        XCTAssertEqual(chats[1]["messages"], 3)
    }

    func testMessageAndChatTimesAreLocalWithOffsetAtTheSameInstant() throws {
        TimeFormat.zone = TimeZone(identifier: "Europe/Gibraltar")

        defer { TimeFormat.zone = nil }

        let (database, _) = try makeDatabase()
        let rows = try database.messages(chat: "chat123", since: Date().addingTimeInterval(-86_400), limit: 5)
        let chats = try database.chats(limit: 5)
        let message = try XCTUnwrap(rows[0]["date"]?.string)
        let last = try XCTUnwrap(chats[0]["lastMessage"]?.string)

        XCTAssertTrue(message.hasSuffix("+01:00") || message.hasSuffix("+02:00"), message)
        XCTAssertTrue(last.hasSuffix("+01:00") || last.hasSuffix("+02:00"), last)
        XCTAssertEqual(try XCTUnwrap(ISO8601DateFormatter().date(from: message)).timeIntervalSinceNow, -30, accuracy: 5)
    }

    func testDatabaseIsOpenedReadOnly() throws {
        let (database, _) = try makeDatabase()
        var db: OpaquePointer?

        XCTAssertEqual(sqlite3_open_v2(database.path, &db, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
        XCTAssertNotEqual(sqlite3_exec(db, "DELETE FROM message", nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)

        XCTAssertEqual(try database.messages(chat: nil, since: Date().addingTimeInterval(-86_400), limit: 50).count, 3)
    }
}
