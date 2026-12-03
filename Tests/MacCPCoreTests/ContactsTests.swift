import SQLite3
import XCTest
@testable import MacCPCore

final class FakeContacts: ContactsProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var counts: (all: Int, named: Int, requests: Int) = (0, 0, 0)
    var authorization: PermissionStatus
    var grantOnRequest: Bool
    var records: [ContactRecord]

    init(authorization: PermissionStatus = .granted, grantOnRequest: Bool = true, records: [ContactRecord] = FakeContacts.sample) {
        self.authorization = authorization
        self.grantOnRequest = grantOnRequest
        self.records = records
    }

    static let sample = [
        ContactRecord(name: "Ana García", organization: nil, phones: ["+44 7700 900001", "(555) 010-9999"], emails: ["Ana@Example.com"]),
        ContactRecord(name: "Bob Builder", organization: "Builders Ltd", phones: ["020 7946 0000"], emails: ["bob@builders.example"]),
        ContactRecord(name: "Garcia Ltd", organization: "Garcia Ltd", phones: [], emails: [])
    ]

    var allFetches: Int { lock.withLock { counts.all } }
    var requests: Int { lock.withLock { counts.requests } }

    func requestAccess() async throws -> Bool {
        lock.withLock {
            counts.requests += 1

            if grantOnRequest {
                authorization = .granted
            } else {
                authorization = .denied
            }
        }

        return grantOnRequest
    }

    func contacts(matchingName name: String?) throws -> [ContactRecord] {
        lock.withLock {
            guard let name else {
                counts.all += 1

                return records
            }

            counts.named += 1

            return records.filter { $0.name.range(of: name, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
    }
}

final class ContactHandleTests: XCTestCase {
    func testPhoneNumbersInDifferentFormatsShareOneKey() {
        let keys = ["+44 7700 900001", "+447700900001", "07700 900001", "(+44) 7700-900001", "7700.900.001"].map { ContactDirectory.handleKey($0) }

        XCTAssertEqual(Set(keys).count, 1)
        XCTAssertNotNil(keys[0])
    }

    func testDifferentNumbersDoNotCollide() {
        XCTAssertNotEqual(ContactDirectory.handleKey("+447700900001"), ContactDirectory.handleKey("+447700900002"))
    }

    func testEmailKeysIgnoreCaseAndSurroundingSpace() {
        XCTAssertEqual(ContactDirectory.handleKey(" Ana@Example.COM "), ContactDirectory.handleKey("ana@example.com"))
        XCTAssertNotEqual(ContactDirectory.handleKey("ana@example.com"), ContactDirectory.handleKey("anb@example.com"))
    }

    func testGroupChatIdentifiersAndShortNumbersAreNeverHandles() {
        XCTAssertNil(ContactDirectory.handleKey("chat123456789012"))
        XCTAssertNil(ContactDirectory.handleKey("123456"))
        XCTAssertNil(ContactDirectory.handleKey(""))
        XCTAssertNil(ContactDirectory.handleKey("abc"))
        XCTAssertNil(ContactDirectory.handleKey("+44 abc 7700900001"))
    }

    func testDirectoryResolvesAcrossFormatsAndKinds() throws {
        let directory = ContactDirectory(provider: FakeContacts())

        XCTAssertEqual(try directory.displayName(forHandle: "+447700900001"), "Ana García")
        XCTAssertEqual(try directory.displayName(forHandle: "07700900001"), "Ana García")
        XCTAssertEqual(try directory.displayName(forHandle: "5550109999"), "Ana García")
        XCTAssertEqual(try directory.displayName(forHandle: "ANA@example.com"), "Ana García")
        XCTAssertEqual(try directory.displayName(forHandle: "bob@builders.example"), "Bob Builder")
        XCTAssertNil(try directory.displayName(forHandle: "+447700900099"))
        XCTAssertNil(try directory.displayName(forHandle: "chat123456789012"))
    }

    func testIndexIsCachedThenRefreshedAfterTheWindow() throws {
        let provider = FakeContacts()
        let directory = ContactDirectory(provider: provider)
        let start = Date()

        _ = try directory.displayName(forHandle: "+447700900001", now: start)
        _ = try directory.displayName(forHandle: "bob@builders.example", now: start.addingTimeInterval(30))

        XCTAssertEqual(provider.allFetches, 1)

        provider.records = [ContactRecord(name: "Changed", phones: ["+447700900001"])]

        XCTAssertEqual(try directory.displayName(forHandle: "+447700900001", now: start.addingTimeInterval(30)), "Ana García")
        XCTAssertEqual(try directory.displayName(forHandle: "+447700900001", now: start.addingTimeInterval(61)), "Changed")
        XCTAssertEqual(provider.allFetches, 2)
    }
}

final class ContactsLookupToolTests: XCTestCase {
    private let allowed = Client(name: "c", token: "t", tools: Config.defaultEnabledTools.union(["contacts_lookup"]))

    private func handler(_ provider: ContactsProviding, enabled: Bool = true, audit: URL? = nil) -> MCPHandler {
        var config = Config()

        if enabled {
            config.enabledTools.insert("contacts_lookup")
        }

        let store = ConfigStore(config: config)
        let tools = Registry.makeTools(runner: RecordingRunner(), confirmer: FixedConfirmer(.declined), config: store, messages: MessagesDatabase(path: "/nonexistent"), contacts: provider)

        return MCPHandler(tools: tools, config: store, audit: AuditLog(url: audit))
    }

    private func lookup(_ handler: MCPHandler, _ arguments: String, as client: Client? = nil) async throws -> JSONValue {
        let json = #"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"contacts_lookup","arguments":\#(arguments)}}"#
        let reply = await handler.handle(Data(json.utf8), client: client ?? allowed)
        let data = try XCTUnwrap(reply)

        return try JSONDecoder().decode(JSONValue.self, from: data)
    }

    private func text(_ response: JSONValue) -> String {
        response["result"]?["content"]?.array?[0]["text"]?.string ?? ""
    }

    private func names(_ response: JSONValue) throws -> [String] {
        let rows = try JSONDecoder().decode(JSONValue.self, from: Data(text(response).utf8))

        return rows.array?.compactMap { $0["name"]?.string } ?? []
    }

    func testToolIsOffByDefaultEverywhere() {
        XCTAssertFalse(Config.defaultEnabledTools.contains("contacts_lookup"))
        XCTAssertFalse(Config().enabledTools.contains("contacts_lookup"))
    }

    func testNameSearchIgnoresCaseAndAccents() async throws {
        let response = try await lookup(handler(FakeContacts()), #"{"name":"garcia"}"#)

        XCTAssertEqual(response["result"]?["isError"], false)
        XCTAssertEqual(try names(response), ["Ana García", "Garcia Ltd"])
    }

    func testHandleLookupReturnsOnlyTheMatchingContactWithItsFields() async throws {
        let response = try await lookup(handler(FakeContacts()), #"{"handle":"07700 900001"}"#)
        let rows = try JSONDecoder().decode(JSONValue.self, from: Data(text(response).utf8))

        XCTAssertEqual(rows.array?.count, 1)
        XCTAssertEqual(rows.array?[0]["name"], "Ana García")
        XCTAssertEqual(rows.array?[0]["emails"], ["Ana@Example.com"])
        XCTAssertEqual(rows.array?[0]["phones"]?.array?.count, 2)
        XCTAssertEqual(Set(rows.array?[0].object?.keys.map { $0 } ?? []), ["name", "organization", "phones", "emails"])
    }

    func testNoMatchIsAnEmptyListNotAnError() async throws {
        let response = try await lookup(handler(FakeContacts()), #"{"handle":"+10000000000"}"#)

        XCTAssertEqual(response["result"]?["isError"], false)
        XCTAssertEqual(try names(response), [])
    }

    func testLimitAppliesAndIsValidated() async throws {
        let provider = FakeContacts(records: (1...40).map { ContactRecord(name: "Person \($0)") })
        let limited = try await lookup(handler(provider), #"{"name":"Person","limit":3}"#)
        let defaulted = try await lookup(handler(provider), #"{"name":"Person"}"#)
        let tooMany = try await lookup(handler(provider), #"{"name":"Person","limit":26}"#)

        XCTAssertEqual(try names(limited).count, 3)
        XCTAssertEqual(try names(defaulted).count, 10)
        XCTAssertEqual(tooMany["result"]?["isError"], true)
    }

    func testExactlyOneOfNameOrHandleIsRequired() async throws {
        let target = handler(FakeContacts())

        for arguments in ["{}", #"{"name":"a","handle":"b@example.com"}"#, #"{"name":"  "}"#, #"{"name":5}"#] {
            let response = try await lookup(target, arguments)

            XCTAssertEqual(response["result"]?["isError"], true, arguments)
        }

        let long = try await lookup(target, #"{"name":"\#(String(repeating: "a", count: 101))"}"#)

        XCTAssertEqual(long["result"]?["isError"], true)
    }

    func testClientWithoutTheToolOrWithTheSwitchOffCannotCallIt() async throws {
        let provider = FakeContacts()
        let without = Client(name: "r", token: "r", tools: Config.defaultEnabledTools)
        let denied = try await lookup(handler(provider), #"{"name":"ana"}"#, as: without)
        let off = try await lookup(handler(provider, enabled: false), #"{"name":"ana"}"#)

        XCTAssertEqual(denied["error"]?["code"], -32602)
        XCTAssertEqual(off["error"]?["code"], -32602)
        XCTAssertEqual(provider.allFetches, 0)
    }

    func testDeniedAccessIsAnErrorThatNeverReturnsDataOrAsksAgain() async throws {
        let provider = FakeContacts(authorization: .denied)
        let response = try await lookup(handler(provider), #"{"name":"ana"}"#)

        XCTAssertEqual(response["result"]?["isError"], true)
        XCTAssertTrue(text(response).contains("Privacy & Security > Contacts"))
        XCTAssertEqual(provider.requests, 0)
        XCTAssertFalse(text(response).contains("Ana"))
    }

    func testNotAskedYetPromptsOnceThenAnswers() async throws {
        let provider = FakeContacts(authorization: .notRequested)
        let target = handler(provider)
        let first = try await lookup(target, #"{"name":"ana"}"#)
        let second = try await lookup(target, #"{"name":"ana"}"#)

        XCTAssertEqual(try names(first), ["Ana García"])
        XCTAssertEqual(try names(second), ["Ana García"])
        XCTAssertEqual(provider.requests, 1)
    }

    func testRefusingThePromptGivesAnErrorAndNoData() async throws {
        let provider = FakeContacts(authorization: .notRequested, grantOnRequest: false)
        let response = try await lookup(handler(provider), #"{"name":"ana"}"#)

        XCTAssertEqual(response["result"]?["isError"], true)
        XCTAssertTrue(text(response).contains("denied"))
        XCTAssertFalse(text(response).contains("Ana"))
    }

    func testAuditLogKeepsNoNamesPhonesOrEmails() async throws {
        let file = try temporaryDirectory().appendingPathComponent("audit.jsonl")
        let target = handler(FakeContacts(), audit: file)

        _ = try await lookup(target, #"{"name":"Ana"}"#)
        _ = try await lookup(target, #"{"handle":"+447700900001"}"#)

        let log = try String(contentsOf: file, encoding: .utf8)

        XCTAssertFalse(log.contains("Ana"))
        XCTAssertFalse(log.contains("7700900001"))
        XCTAssertTrue(log.contains(#""tool":"contacts_lookup""#))
        XCTAssertTrue(log.contains(#""by":"handle""#))
    }
}

final class ChatEnrichmentTests: XCTestCase {
    private let withContacts = Client(name: "c", token: "t", tools: Config.defaultEnabledTools.union(["contacts_lookup"]))
    private let withoutContacts = Client(name: "r", token: "r", tools: Config.defaultEnabledTools)

    private func makeMessages() throws -> MessagesDatabase {
        let path = try temporaryDirectory().appendingPathComponent("chat.db").path
        var db: OpaquePointer?

        XCTAssertEqual(sqlite3_open(path, &db), SQLITE_OK)

        let now = MessagesDatabase.appleRaw(Date())
        let schema = """
        CREATE TABLE handle (ROWID INTEGER PRIMARY KEY, id TEXT);
        CREATE TABLE chat (ROWID INTEGER PRIMARY KEY, chat_identifier TEXT, display_name TEXT, service_name TEXT);
        CREATE TABLE message (ROWID INTEGER PRIMARY KEY, date INTEGER, is_from_me INTEGER, handle_id INTEGER, text TEXT, attributedBody BLOB, cache_has_attachments INTEGER DEFAULT 0);
        CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER);
        INSERT INTO chat VALUES (1, '+447700900001', NULL, 'iMessage'), (2, 'chat123456789012', 'Family', 'iMessage'), (3, 'ana@example.com', NULL, 'iMessage'), (4, '+447700900077', NULL, 'SMS');
        INSERT INTO message VALUES (1, \(now - 4), 0, 0, 'a', NULL, 0), (2, \(now - 3), 0, 0, 'b', NULL, 0), (3, \(now - 2), 0, 0, 'c', NULL, 0), (4, \(now - 1), 0, 0, 'd', NULL, 0);
        INSERT INTO chat_message_join VALUES (1, 1), (2, 2), (3, 3), (4, 4);
        """

        XCTAssertEqual(sqlite3_exec(db, schema, nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)

        return MessagesDatabase(path: path)
    }

    private func chats(provider: FakeContacts, enabled: Bool = true, as client: Client) async throws -> [[String: JSONValue]] {
        var config = Config()

        if enabled {
            config.enabledTools.insert("contacts_lookup")
        }

        let store = ConfigStore(config: config)
        let tools = Registry.makeTools(runner: RecordingRunner(), confirmer: FixedConfirmer(.declined), config: store, messages: try makeMessages(), contacts: provider)
        let handler = MCPHandler(tools: tools, config: store, audit: AuditLog(url: nil))
        let json = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"messages_list_chats","arguments":{}}}"#
        let reply = await handler.handle(Data(json.utf8), client: client)
        let data = try XCTUnwrap(reply)
        let response = try JSONDecoder().decode(JSONValue.self, from: data)
        let text = try XCTUnwrap(response["result"]?["content"]?.array?[0]["text"]?.string)
        let rows = try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))

        return rows.array?.compactMap { $0.object } ?? []
    }

    private func contact(_ rows: [[String: JSONValue]], _ chat: String) -> JSONValue? {
        rows.first { $0["chat"]?.string == chat }?["contact"]
    }

    func testKnownPhoneAndEmailChatsGetTheContactNameAndOthersDoNot() async throws {
        let rows = try await chats(provider: FakeContacts(), as: withContacts)

        XCTAssertEqual(rows.count, 4)
        XCTAssertEqual(contact(rows, "+447700900001"), "Ana García")
        XCTAssertEqual(contact(rows, "ana@example.com"), "Ana García")
        XCTAssertNil(contact(rows, "+447700900077"))
        XCTAssertNil(contact(rows, "chat123456789012"))
        XCTAssertEqual(rows.first { $0["chat"]?.string == "chat123456789012" }?["name"], "Family")
    }

    func testClientWithoutContactsToolGetsNoNamesEvenThoughTheToolIsOn() async throws {
        let provider = FakeContacts()
        let rows = try await chats(provider: provider, as: withoutContacts)

        XCTAssertEqual(rows.count, 4)
        XCTAssertTrue(rows.allSatisfy { $0["contact"] == nil })
        XCTAssertEqual(provider.allFetches, 0)
    }

    func testGlobalSwitchOffMeansNoNamesForAnyClient() async throws {
        let provider = FakeContacts()
        let rows = try await chats(provider: provider, enabled: false, as: withContacts)

        XCTAssertTrue(rows.allSatisfy { $0["contact"] == nil })
        XCTAssertEqual(provider.allFetches, 0)
    }

    func testListingChatsNeverTriggersAPermissionPromptOrFails() async throws {
        let notAsked = FakeContacts(authorization: .notRequested)
        let denied = FakeContacts(authorization: .denied)

        let first = try await chats(provider: notAsked, as: withContacts)
        let second = try await chats(provider: denied, as: withContacts)

        XCTAssertEqual(first.count, 4)
        XCTAssertEqual(second.count, 4)
        XCTAssertTrue((first + second).allSatisfy { $0["contact"] == nil })
        XCTAssertEqual(notAsked.requests, 0)
        XCTAssertEqual(denied.requests, 0)
        XCTAssertEqual(notAsked.allFetches + denied.allFetches, 0)
    }
}

final class RecentEnrichmentTests: XCTestCase {
    private let withContacts = Client(name: "c", token: "t", tools: Config.defaultEnabledTools.union(["contacts_lookup"]))
    private let withoutContacts = Client(name: "r", token: "r", tools: Config.defaultEnabledTools)

    private func makeMessages() throws -> MessagesDatabase {
        let path = try temporaryDirectory().appendingPathComponent("chat.db").path
        var db: OpaquePointer?

        XCTAssertEqual(sqlite3_open(path, &db), SQLITE_OK)

        let now = MessagesDatabase.appleRaw(Date())
        let schema = """
        CREATE TABLE handle (ROWID INTEGER PRIMARY KEY, id TEXT);
        CREATE TABLE chat (ROWID INTEGER PRIMARY KEY, chat_identifier TEXT, display_name TEXT, service_name TEXT);
        CREATE TABLE message (ROWID INTEGER PRIMARY KEY, date INTEGER, is_from_me INTEGER, handle_id INTEGER, text TEXT, attributedBody BLOB, cache_has_attachments INTEGER DEFAULT 0);
        CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER);
        INSERT INTO handle VALUES (1, '+447700900001'), (2, 'bob@builders.example'), (3, '+447700900077');
        INSERT INTO chat VALUES (1, '+447700900001', NULL, 'iMessage'), (2, 'chat123456789012', 'Family', 'iMessage');
        INSERT INTO message VALUES (1, \(now - 5), 0, 1, 'from ana in group', NULL, 0);
        INSERT INTO message VALUES (2, \(now - 4), 0, 2, 'from bob in group', NULL, 0);
        INSERT INTO message VALUES (3, \(now - 3), 0, 3, 'from stranger in group', NULL, 0);
        INSERT INTO message VALUES (4, \(now - 2), 1, 1, 'sent by me one to one', NULL, 0);
        INSERT INTO message VALUES (5, \(now - 1), 0, 1, 'ana one to one', NULL, 0);
        INSERT INTO chat_message_join VALUES (2, 1), (2, 2), (2, 3), (1, 4), (1, 5);
        """

        XCTAssertEqual(sqlite3_exec(db, schema, nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)

        return MessagesDatabase(path: path)
    }

    private func recent(provider: FakeContacts, enabled: Bool = true, as client: Client) async throws -> [String: [String: JSONValue]] {
        var config = Config()

        if enabled {
            config.enabledTools.insert("contacts_lookup")
        }

        let store = ConfigStore(config: config)
        let tools = Registry.makeTools(runner: RecordingRunner(), confirmer: FixedConfirmer(.declined), config: store, messages: try makeMessages(), contacts: provider)
        let handler = MCPHandler(tools: tools, config: store, audit: AuditLog(url: nil))
        let json = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"messages_recent","arguments":{}}}"#
        let reply = await handler.handle(Data(json.utf8), client: client)
        let data = try XCTUnwrap(reply)
        let response = try JSONDecoder().decode(JSONValue.self, from: data)
        let text = try XCTUnwrap(response["result"]?["content"]?.array?[0]["text"]?.string)
        let rows = try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
        var byText: [String: [String: JSONValue]] = [:]

        for row in rows.array ?? [] {
            if let object = row.object, let key = object["text"]?.string {
                byText[key] = object
            }
        }

        return byText
    }

    func testSendersAndOneToOneChatsGetNamesWhileStrangersAndGroupsDoNot() async throws {
        let rows = try await recent(provider: FakeContacts(), as: withContacts)

        XCTAssertEqual(rows.count, 5)
        XCTAssertEqual(rows["from ana in group"]?["fromContact"], "Ana García")
        XCTAssertEqual(rows["from bob in group"]?["fromContact"], "Bob Builder")
        XCTAssertNil(rows["from stranger in group"]?["fromContact"])
        XCTAssertNil(rows["from ana in group"]?["chatContact"])
        XCTAssertEqual(rows["ana one to one"]?["chatContact"], "Ana García")
        XCTAssertEqual(rows["ana one to one"]?["fromContact"], "Ana García")
    }

    func testMyOwnMessagesGetNoSenderNameButTheirChatIsNamed() async throws {
        let rows = try await recent(provider: FakeContacts(), as: withContacts)

        XCTAssertEqual(rows["sent by me one to one"]?["from"], "me")
        XCTAssertNil(rows["sent by me one to one"]?["fromContact"])
        XCTAssertEqual(rows["sent by me one to one"]?["chatContact"], "Ana García")
    }

    func testOriginalFieldsAreUnchangedByEnrichment() async throws {
        let plain = try await recent(provider: FakeContacts(), enabled: false, as: withContacts)
        let enriched = try await recent(provider: FakeContacts(), as: withContacts)

        for (key, row) in plain {
            for field in ["date", "chat", "from", "text", "hasAttachment"] {
                XCTAssertEqual(enriched[key]?[field], row[field], "\(key) \(field)")
            }
        }
    }

    func testNoNamesWithoutTheClientToolTheGlobalSwitchOrAccess() async throws {
        let provider = FakeContacts()
        let notAsked = FakeContacts(authorization: .notRequested)
        let denied = FakeContacts(authorization: .denied)

        let results = [
            try await recent(provider: provider, as: withoutContacts),
            try await recent(provider: provider, enabled: false, as: withContacts),
            try await recent(provider: notAsked, as: withContacts),
            try await recent(provider: denied, as: withContacts)
        ]

        for rows in results {
            XCTAssertEqual(rows.count, 5)
            XCTAssertTrue(rows.values.allSatisfy { $0["fromContact"] == nil && $0["chatContact"] == nil })
        }

        XCTAssertEqual(provider.allFetches + notAsked.allFetches + denied.allFetches, 0)
        XCTAssertEqual(notAsked.requests + denied.requests, 0)
    }
}
