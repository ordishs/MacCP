import SQLite3
import XCTest
@testable import MacCPCore

final class WhatsAppTests: XCTestCase {
    private func makeDatabase(sessionsExtra: String = "") throws -> WhatsAppDatabase {
        let path = try temporaryDirectory().appendingPathComponent("ChatStorage.sqlite").path
        var db: OpaquePointer?

        XCTAssertEqual(sqlite3_open(path, &db), SQLITE_OK)

        let now = Date().timeIntervalSinceReferenceDate
        let schema = """
        CREATE TABLE ZWACHATSESSION (Z_PK INTEGER PRIMARY KEY, ZSESSIONTYPE INTEGER, ZCONTACTJID TEXT, ZPARTNERNAME TEXT, ZLASTMESSAGEDATE REAL, ZUNREADCOUNT INTEGER, ZARCHIVED INTEGER);
        CREATE TABLE ZWAGROUPMEMBER (Z_PK INTEGER PRIMARY KEY, ZMEMBERJID TEXT, ZCONTACTNAME TEXT);
        CREATE TABLE ZWAMESSAGE (Z_PK INTEGER PRIMARY KEY, ZCHATSESSION INTEGER, ZGROUPMEMBER INTEGER, ZISFROMME INTEGER, ZMESSAGETYPE INTEGER, ZMESSAGEDATE REAL, ZFROMJID TEXT, ZPUSHNAME TEXT, ZTEXT TEXT);
        INSERT INTO ZWACHATSESSION VALUES
          (1, 0, '111111@lid', 'Ana Perez', \(now - 10), 2, 0),
          (2, 1, '222222@g.us', 'Book Club', \(now - 5), 0, 0),
          (3, 3, 'status@lid.status', NULL, \(now - 1), 0, 0),
          (4, 2, 'status@broadcast', NULL, \(now - 1), 0, 0),
          (5, 0, '333333@lid', NULL, \(now - 100), 0, 1),
          (6, 0, NULL, 'No Jid', \(now - 1), 0, 0);
        INSERT INTO ZWAGROUPMEMBER VALUES (1, '444444@lid', 'Bea Member'), (2, '555555@lid', NULL);
        INSERT INTO ZWAMESSAGE VALUES
          (1, 1, NULL, 0, 0, \(now - 3000), '111111@lid', 'Ana', 'hello from ana'),
          (2, 1, NULL, 1, 0, \(now - 2000), NULL, NULL, 'my reply'),
          (3, 2, 1, 0, 0, \(now - 1000), '222222@g.us', 'BeaPush', 'group hello'),
          (4, 2, 2, 0, 0, \(now - 900), '222222@g.us', 'Push Only', 'from push name'),
          (5, 2, NULL, 0, 6, \(now - 800), NULL, NULL, 'group event noise'),
          (6, 1, NULL, 0, 1, \(now - 700), '111111@lid', 'Ana', NULL),
          (7, 1, NULL, 0, 0, \(now - 400000), '111111@lid', 'Ana', 'too old'),
          (8, 3, NULL, 0, 0, \(now - 600), 'x@lid', 'S', 'status update'),
          (9, 5, NULL, 0, 0, \(now - 500), '333333@lid', NULL, 'unnamed chat');
        \(sessionsExtra)
        """

        XCTAssertEqual(sqlite3_exec(db, schema, nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)

        return WhatsAppDatabase(path: path)
    }

    func testChatsAreRealOnesNewestFirstWithoutStatusBroadcastOrJidlessRows() throws {
        let chats = try makeDatabase().chats(limit: 20)

        XCTAssertEqual(chats.map { $0["chat"]?.string }, ["222222@g.us", "111111@lid", "333333@lid"])
        XCTAssertEqual(chats[0]["name"], "Book Club")
        XCTAssertEqual(chats[0]["group"], true)
        XCTAssertEqual(chats[1]["group"], false)
        XCTAssertEqual(chats[1]["unread"], 2)
        XCTAssertEqual(chats[2]["name"], .null)
        XCTAssertEqual(chats[2]["archived"], true)
    }

    func testChatLimitAppliesAndTimesCarryAnOffset() throws {
        let chats = try makeDatabase().chats(limit: 1)

        XCTAssertEqual(chats.count, 1)
        XCTAssertTrue(chats[0]["lastMessage"]?.string?.range(of: #"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d[+-]\d\d:\d\d$"#, options: .regularExpression) != nil, "\(chats[0])")
    }

    func testMessagesNewestFirstSkipStatusSystemEventsAndOldOnes() throws {
        let rows = try makeDatabase().messages(chat: nil, since: Date().addingTimeInterval(-86_400), limit: 50)
        let texts = rows.map { $0["text"]?.string ?? "" }

        XCTAssertEqual(texts, ["unnamed chat", "", "from push name", "group hello", "my reply", "hello from ana"])
        XCTAssertFalse(texts.contains("group event noise"))
        XCTAssertFalse(texts.contains("status update"))
        XCTAssertFalse(texts.contains("too old"))
    }

    func testSendersUseMemberNameThenPushNameAndMyMessagesAreMe() throws {
        let rows = try makeDatabase().messages(chat: nil, since: Date().addingTimeInterval(-86_400), limit: 50)

        func row(_ text: String) -> [String: JSONValue]? {
            rows.first { $0["text"]?.string == text }?.object
        }

        XCTAssertEqual(row("group hello")?["from"], "444444@lid")
        XCTAssertEqual(row("group hello")?["fromName"], "Bea Member")
        XCTAssertEqual(row("from push name")?["from"], "555555@lid")
        XCTAssertEqual(row("from push name")?["fromName"], "Push Only")
        XCTAssertEqual(row("hello from ana")?["from"], "111111@lid")
        XCTAssertEqual(row("hello from ana")?["fromName"], "Ana")
        XCTAssertEqual(row("my reply")?["from"], "me")
        XCTAssertNil(row("my reply")?["fromName"])
        XCTAssertEqual(row("group hello")?["group"], true)
        XCTAssertEqual(row("group hello")?["chatName"], "Book Club")
    }

    func testMediaIsLabelledByTypeAndNeverDownloaded() throws {
        let rows = try makeDatabase().messages(chat: "111111@lid", since: Date().addingTimeInterval(-86_400), limit: 50)
        let media = rows.first { $0["type"]?.string == "image" }

        XCTAssertEqual(media?["text"], "")
        XCTAssertEqual(WhatsAppDatabase.typeName(0), "text")
        XCTAssertEqual(WhatsAppDatabase.typeName(999), "other")
    }

    func testFilterByChatAndLimit() throws {
        let database = try makeDatabase()
        let one = try database.messages(chat: "222222@g.us", since: Date().addingTimeInterval(-86_400), limit: 50)
        let capped = try database.messages(chat: nil, since: Date().addingTimeInterval(-86_400), limit: 2)

        XCTAssertEqual(one.count, 2)
        XCTAssertTrue(one.allSatisfy { $0["chat"] == "222222@g.us" })
        XCTAssertEqual(capped.count, 2)
    }

    func testChatIdIsBoundNotConcatenated() throws {
        let rows = try makeDatabase().messages(chat: "x' OR '1'='1", since: Date().addingTimeInterval(-86_400), limit: 50)

        XCTAssertTrue(rows.isEmpty)
    }

    func testDatabaseIsOpenedReadOnly() throws {
        let database = try makeDatabase()
        var db: OpaquePointer?

        XCTAssertEqual(sqlite3_open_v2(database.path, &db, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        sqlite3_close(db)

        _ = try database.chats(limit: 5)

        let sizeBefore = try FileManager.default.attributesOfItem(atPath: database.path)[.size] as? Int
        _ = try database.messages(chat: nil, since: Date.distantPast, limit: 5)
        let sizeAfter = try FileManager.default.attributesOfItem(atPath: database.path)[.size] as? Int

        XCTAssertEqual(sizeBefore, sizeAfter)
    }

    func testMissingDatabaseGivesAClearErrorNotACrash() {
        XCTAssertThrowsError(try WhatsAppDatabase(path: "/nonexistent/ChatStorage.sqlite").chats(limit: 5))
    }

    private func handler(enabled: Bool, database: WhatsAppDatabase) -> MCPHandler {
        var config = Config()

        if enabled {
            config.enabledTools.formUnion(["whatsapp_list_chats", "whatsapp_recent"])
        }

        let store = ConfigStore(config: config)
        let tools = Registry.makeTools(runner: RecordingRunner(), confirmer: FixedConfirmer(.declined), config: store, messages: MessagesDatabase(path: "/nonexistent"), whatsapp: database)

        return MCPHandler(tools: tools, config: store, audit: AuditLog(url: nil))
    }

    private func send(_ handler: MCPHandler, _ json: String, as client: Client) async throws -> Data {
        let reply = await handler.handle(Data(json.utf8), client: client)

        return try XCTUnwrap(reply)
    }

    func testToolsAreOffByDefaultAndGatedPerClient() async throws {
        XCTAssertFalse(Config.defaultEnabledTools.contains("whatsapp_list_chats"))
        XCTAssertFalse(Config.defaultEnabledTools.contains("whatsapp_recent"))

        let database = try makeDatabase()
        let allowed = Client(name: "w", token: "w", tools: Config.defaultEnabledTools.union(["whatsapp_list_chats", "whatsapp_recent"]))
        let plain = Client(name: "r", token: "r", tools: Config.defaultEnabledTools)
        let json = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"whatsapp_list_chats","arguments":{}}}"#

        let ok = try await send(handler(enabled: true, database: database), json, as: allowed)
        let refused = try await send(handler(enabled: true, database: database), json, as: plain)
        let off = try await send(handler(enabled: false, database: database), json, as: allowed)

        XCTAssertTrue(String(decoding: ok, as: UTF8.self).contains("Book Club"))
        XCTAssertTrue(String(decoding: refused, as: UTF8.self).contains("Unknown tool"))
        XCTAssertTrue(String(decoding: off, as: UTF8.self).contains("Unknown tool"))
    }

    func testToolArgumentsAreValidated() async throws {
        let target = handler(enabled: true, database: try makeDatabase())
        let allowed = Client(name: "w", token: "w", tools: ["whatsapp_recent", "whatsapp_list_chats"])

        for arguments in [#"{"limit":0}"#, #"{"limit":201}"#, #"{"since_hours":0}"#, #"{"chat":5}"#] {
            let json = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"whatsapp_recent","arguments":\#(arguments)}}"#
            let reply = try await send(target, json, as: allowed)

            XCTAssertTrue(String(decoding: reply, as: UTF8.self).contains(#""isError":true"#), arguments)
        }
    }
}
