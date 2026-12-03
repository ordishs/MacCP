import XCTest
@testable import MacCPCore

final class ClientStoreTests: XCTestCase {
    func testFreshInstallCreatesOneReadOnlyDefaultClient() throws {
        let url = try temporaryDirectory().appendingPathComponent("clients.json")
        let store = try ClientStore.load(from: url)

        XCTAssertEqual(store.all.count, 1)
        XCTAssertEqual(store.all[0].name, "default")
        XCTAssertEqual(store.all[0].token.count, 64)
        XCTAssertEqual(store.all[0].tools, Config.defaultEnabledTools)
        XCTAssertFalse(store.all[0].tools.contains("mail_send"))
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int, 0o600)
    }

    func testLegacyTokenMigratesToDefaultClientKeepingTokenAndToolsThenIsRemoved() throws {
        let directory = try temporaryDirectory()
        let legacy = directory.appendingPathComponent("token")
        let url = directory.appendingPathComponent("clients.json")
        let token = String(repeating: "ab", count: 32)
        let tools = Config.defaultEnabledTools.union(["mail_send"])

        try token.write(to: legacy, atomically: true, encoding: .utf8)

        let store = try ClientStore.load(from: url, legacyTokenFile: legacy, migrateTools: tools)

        XCTAssertEqual(store.all.count, 1)
        XCTAssertEqual(store.all[0].name, "default")
        XCTAssertEqual(store.all[0].token, token)
        XCTAssertEqual(store.all[0].tools, tools)
        XCTAssertEqual(store.authenticate(token)?.name, "default")
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacy.path))
        XCTAssertEqual(try ClientStore.load(from: url).all[0].token, token)
    }

    func testShortOrExistingLegacyDataNeverOverridesOrWidens() throws {
        let directory = try temporaryDirectory()
        let legacy = directory.appendingPathComponent("token")
        let url = directory.appendingPathComponent("clients.json")

        try "short".write(to: legacy, atomically: true, encoding: .utf8)

        let fresh = try ClientStore.load(from: url, legacyTokenFile: legacy)

        XCTAssertNotEqual(fresh.all[0].token, "short")
        XCTAssertEqual(fresh.all[0].token.count, 64)

        let again = String(repeating: "cd", count: 32)

        try again.write(to: legacy, atomically: true, encoding: .utf8)

        let reloaded = try ClientStore.load(from: url, legacyTokenFile: legacy, migrateTools: ["mail_send"])

        XCTAssertEqual(reloaded.all[0].token, fresh.all[0].token)
        XCTAssertNil(reloaded.authenticate(again))
        XCTAssertTrue(FileManager.default.fileExists(atPath: legacy.path))
    }

    func testCorruptClientsFileFailsLoudly() throws {
        let url = try temporaryDirectory().appendingPathComponent("clients.json")
        try Data("{broken".utf8).write(to: url)

        XCTAssertThrowsError(try ClientStore.load(from: url))
    }

    func testAddValidatesNamesAndRejectsDuplicatesIgnoringCase() throws {
        let store = try ClientStore.load(from: try temporaryDirectory().appendingPathComponent("clients.json"))

        for bad in ["", " ", "-lead", " lead", "trail ", "bad/char", "quote\"d", "new\nline", String(repeating: "a", count: 41), "emoji😀"] {
            XCTAssertThrowsError(try store.add(name: bad), bad)
        }

        XCTAssertNoThrow(try store.add(name: "localcode"))
        XCTAssertNoThrow(try store.add(name: "Hermes 2.0_x-y"))
        XCTAssertThrowsError(try store.add(name: "LOCALCODE"))
        XCTAssertThrowsError(try store.add(name: "Default"))
        XCTAssertEqual(store.all.map { $0.name }, ["default", "localcode", "Hermes 2.0_x-y"])
    }

    func testNewClientsAreReadOnlyWithDistinctRandomTokens() throws {
        let store = try ClientStore.load(from: try temporaryDirectory().appendingPathComponent("clients.json"))
        let a = try store.add(name: "a")
        let b = try store.add(name: "b")

        XCTAssertEqual(a.tools, Config.defaultEnabledTools)
        XCTAssertFalse(a.tools.contains("mail_send"))
        XCTAssertEqual(a.token.count, 64)
        XCTAssertEqual(Set([a.token, b.token, store.all[0].token]).count, 3)
        XCTAssertTrue(a.token.allSatisfy { $0.isHexDigit })
    }

    func testAuthenticateMatchesExactTokenOnlyAndReturnsTheRightClient() throws {
        let store = try ClientStore.load(from: try temporaryDirectory().appendingPathComponent("clients.json"))
        let a = try store.add(name: "a")
        let b = try store.add(name: "b")

        XCTAssertEqual(store.authenticate(a.token)?.name, "a")
        XCTAssertEqual(store.authenticate(b.token)?.name, "b")
        XCTAssertNil(store.authenticate(""))
        XCTAssertNil(store.authenticate(String(a.token.dropLast())))
        XCTAssertNil(store.authenticate(a.token + "0"))
        XCTAssertNil(store.authenticate(a.token.uppercased()))
        XCTAssertNil(store.authenticate("Bearer " + a.token))
    }

    func testRotateReplacesTheTokenKeepsToolsAndPersists() throws {
        let url = try temporaryDirectory().appendingPathComponent("clients.json")
        let store = try ClientStore.load(from: url)
        let before = try store.add(name: "a")

        try store.setTool(client: "a", tool: "mail_send", enabled: true)

        let after = try store.rotate(name: "A")

        XCTAssertNotEqual(after.token, before.token)
        XCTAssertNil(store.authenticate(before.token))
        XCTAssertEqual(store.authenticate(after.token)?.tools.contains("mail_send"), true)
        XCTAssertEqual(try ClientStore.load(from: url).authenticate(after.token)?.name, "a")
        XCTAssertThrowsError(try store.rotate(name: "missing"))
    }

    func testRemoveRevokesTheTokenAndPersists() throws {
        let url = try temporaryDirectory().appendingPathComponent("clients.json")
        let store = try ClientStore.load(from: url)
        let client = try store.add(name: "a")

        try store.remove(name: "a")

        XCTAssertNil(store.authenticate(client.token))
        XCTAssertNil(try ClientStore.load(from: url).authenticate(client.token))
        XCTAssertEqual(try ClientStore.load(from: url).all.count, 1)
        XCTAssertThrowsError(try store.remove(name: "a"))
    }

    func testToolChangesPersistAndUnknownClientIsAnError() throws {
        let url = try temporaryDirectory().appendingPathComponent("clients.json")
        let store = try ClientStore.load(from: url)

        try store.add(name: "a")
        try store.setTool(client: "a", tool: "mail_search", enabled: false)
        try store.setTool(client: "a", tool: "mail_send", enabled: true)

        let reloaded = try XCTUnwrap(try ClientStore.load(from: url).client(named: "a"))

        XCTAssertFalse(reloaded.tools.contains("mail_search"))
        XCTAssertTrue(reloaded.tools.contains("mail_send"))
        XCTAssertThrowsError(try store.setTool(client: "nobody", tool: "mail_search", enabled: true))
    }

    func testConcurrentAddAuthenticateAndRotateAreSafe() async throws {
        let store = try ClientStore.load(from: try temporaryDirectory().appendingPathComponent("clients.json"))
        let seed = store.all[0].token

        await withTaskGroup(of: Void.self) { group in
            for index in 0..<20 {
                group.addTask { _ = try? store.add(name: "c\(index)") }
                group.addTask { _ = store.authenticate(seed) }
                group.addTask { _ = try? store.setTool(client: "default", tool: "mail_search", enabled: index % 2 == 0) }
            }
        }

        XCTAssertEqual(store.all.count, 21)
        XCTAssertEqual(Set(store.all.map { $0.token }).count, 21)
        XCTAssertEqual(try ClientStore.load(from: try XCTUnwrap(URL(string: "file://" + temporaryDirectory().path + "/none.json"))).all.count, 1)
    }
}

final class ClientEnforcementTests: XCTestCase {
    private let reader = Client(name: "reader", token: "r", tools: Config.defaultEnabledTools)
    private let sender = Client(name: "sender", token: "s", tools: Config.defaultEnabledTools.union(["mail_send"]))

    private func make(runner: RecordingRunner = RecordingRunner(), confirmer: Confirming = FixedConfirmer(.declined), audit: URL? = nil, globallyEnabled: Set<String>? = nil) throws -> (MCPHandler, ConfigStore) {
        var config = Config()
        config.enabledTools = globallyEnabled ?? Config.defaultEnabledTools.union(["mail_send"])

        let store = ConfigStore(config: config)
        let tools = Registry.makeTools(runner: runner, confirmer: confirmer, config: store, mail: try MailFixture().database, messages: MessagesDatabase(path: "/nonexistent"))

        return (MCPHandler(tools: tools, config: store, audit: AuditLog(url: audit)), store)
    }

    private func names(_ handler: MCPHandler, as client: Client) async throws -> Set<String> {
        let reply = await handler.handle(Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#.utf8), client: client)
        let data = try XCTUnwrap(reply)
        let response = try JSONDecoder().decode(JSONValue.self, from: data)

        return Set(response["result"]?["tools"]?.array?.compactMap { $0["name"]?.string } ?? [])
    }

    private func invoke(_ handler: MCPHandler, _ name: String, _ arguments: String, as client: Client) async throws -> JSONValue {
        let json = #"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"\#(name)","arguments":\#(arguments)}}"#
        let reply = await handler.handle(Data(json.utf8), client: client)
        let data = try XCTUnwrap(reply)

        return try JSONDecoder().decode(JSONValue.self, from: data)
    }

    func testEachClientSeesOnlyItsOwnToolsWhenAllAreEnabledGlobally() async throws {
        let (handler, _) = try make()

        let readerNames = try await names(handler, as: reader)
        let senderNames = try await names(handler, as: sender)

        XCTAssertEqual(readerNames, Config.defaultEnabledTools)
        XCTAssertEqual(senderNames, Config.defaultEnabledTools.union(["mail_send"]))
    }

    func testToolOutsideTheClientsListIsRefusedBeforeAnyDialogOrScript() async throws {
        let runner = RecordingRunner()
        let confirmer = FixedConfirmer(.approved)
        let (handler, _) = try make(runner: runner, confirmer: confirmer)
        let response = try await invoke(handler, "mail_send", #"{"to":["a@example.com"],"subject":"s","body":"b"}"#, as: reader)

        XCTAssertEqual(response["error"]?["code"], -32602)
        XCTAssertTrue(confirmer.requests.isEmpty)
        XCTAssertTrue(runner.calls.isEmpty)
    }

    func testClientRemovedFromAToolLosesItImmediately() async throws {
        let (handler, _) = try make()
        var trimmed = reader
        trimmed.tools.remove("mail_search")

        let before = try await invoke(handler, "mail_search", #"{"query":"invoice"}"#, as: reader)
        let after = try await invoke(handler, "mail_search", #"{"query":"invoice"}"#, as: trimmed)

        XCTAssertEqual(before["result"]?["isError"], false)
        XCTAssertEqual(after["error"]?["code"], -32602)
    }

    func testGlobalSwitchIsACeilingOverEveryClient() async throws {
        let (handler, store) = try make()

        try store.setEnabled("mail_send", false)

        let senderNames = try await names(handler, as: sender)
        let response = try await invoke(handler, "mail_send", #"{"to":["a@example.com"],"subject":"s","body":"b"}"#, as: sender)

        XCTAssertFalse(senderNames.contains("mail_send"))
        XCTAssertEqual(response["error"]?["code"], -32602)
    }

    func testClientAllowedToSendStillNeedsTheHumanToConfirm() async throws {
        let runner = RecordingRunner()
        let confirmer = FixedConfirmer(.declined)
        let (handler, _) = try make(runner: runner, confirmer: confirmer)
        let response = try await invoke(handler, "mail_send", #"{"to":["a@example.com"],"subject":"s","body":"b"}"#, as: sender)

        XCTAssertEqual(response["result"]?["isError"], true)
        XCTAssertEqual(confirmer.requests.count, 1)
        XCTAssertTrue(runner.calls.isEmpty)
    }

    func testAuditLogNamesTheClientForEveryOutcome() async throws {
        let file = try temporaryDirectory().appendingPathComponent("audit.jsonl")
        let (handler, _) = try make(audit: file)

        _ = try await invoke(handler, "mail_list_mailboxes", "{}", as: reader)
        _ = try await invoke(handler, "mail_send", "{}", as: reader)
        _ = try await invoke(handler, "mail_send", #"{"to":["a@example.com"],"subject":"s","body":"b"}"#, as: sender)

        let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map { try JSONDecoder().decode(JSONValue.self, from: Data($0.utf8)) }

        XCTAssertEqual(lines.map { $0["client"]?.string }, ["reader", "reader", "sender"])
        XCTAssertEqual(lines.map { $0["outcome"]?.string }, ["ok", "blocked", "denied"])
    }
}

final class ClientHTTPTests: XCTestCase {
    private var server: MCPHTTPServer!
    private var clients: ClientStore!
    private var port: UInt16 = 0
    private var readerToken = ""
    private var senderToken = ""

    override func setUp() async throws {
        var config = Config()
        config.enabledTools.insert("mail_send")

        let store = ConfigStore(config: config)
        let tools = Registry.makeTools(runner: RecordingRunner(), confirmer: FixedConfirmer(.declined), config: store, mail: try MailFixture().database, messages: MessagesDatabase(path: "/nonexistent"))
        let handler = MCPHandler(tools: tools, config: store, audit: AuditLog(url: nil))

        clients = try ClientStore.load(from: try temporaryDirectory().appendingPathComponent("clients.json"))

        let reader = try clients.add(name: "reader")
        let sender = try clients.add(name: "sender", tools: Config.defaultEnabledTools.union(["mail_send"]))

        readerToken = reader.token
        senderToken = sender.token
        server = MCPHTTPServer(handler: handler, clients: clients, port: 0)
        port = try await server.start()
    }

    override func tearDown() async throws {
        server.stop()
    }

    private func post(_ body: String, token: String) async throws -> (Int, String) {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/mcp")!)
        request.httpMethod = "POST"
        request.httpBody = Data(body.utf8)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)

        return ((response as! HTTPURLResponse).statusCode, String(decoding: data, as: UTF8.self))
    }

    private let list = #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#

    func testTwoTokensGetTwoDifferentToolListsOverTheWire() async throws {
        let reader = try await post(list, token: readerToken)
        let sender = try await post(list, token: senderToken)

        XCTAssertEqual(reader.0, 200)
        XCTAssertEqual(sender.0, 200)
        XCTAssertFalse(reader.1.contains("mail_send"))
        XCTAssertTrue(sender.1.contains("mail_send"))
    }

    func testDefaultClientTokenOfAnotherClientIsNotAcceptedAfterRemoval() async throws {
        let before = try await post(list, token: senderToken)

        try clients.remove(name: "sender")

        let after = try await post(list, token: senderToken)
        let other = try await post(list, token: readerToken)

        XCTAssertEqual(before.0, 200)
        XCTAssertEqual(after.0, 401)
        XCTAssertEqual(other.0, 200)
    }

    func testRotationCutsOffTheOldTokenAndTheNewOneWorksWithSamePermissions() async throws {
        let rotated = try clients.rotate(name: "sender")
        let old = try await post(list, token: senderToken)
        let new = try await post(list, token: rotated.token)

        XCTAssertEqual(old.0, 401)
        XCTAssertEqual(new.0, 200)
        XCTAssertTrue(new.1.contains("mail_send"))
    }

    func testPermissionChangeAppliesToTheVeryNextRequest() async throws {
        let before = try await post(list, token: readerToken)

        try clients.setTool(client: "reader", tool: "mail_search", enabled: false)

        let after = try await post(list, token: readerToken)

        XCTAssertTrue(before.1.contains(#""name":"mail_search""#))
        XCTAssertFalse(after.1.contains(#""name":"mail_search""#))
        XCTAssertTrue(after.1.contains(#""name":"mail_read_message""#))
    }

    func testCallingAToolOverHTTPThatTheTokenLacksIsRefused() async throws {
        let call = #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"mail_send","arguments":{"to":["a@example.com"],"subject":"s","body":"b"}}}"#
        let refused = try await post(call, token: readerToken)
        let allowedButDeclined = try await post(call, token: senderToken)

        XCTAssertTrue(refused.1.contains("Unknown tool"))
        XCTAssertTrue(allowedButDeclined.1.contains("declined"))
    }
}

final class AccountLabelAndDefaultSenderTests: XCTestCase {
    func testConfiguredLabelNamesAnAccountTheSystemDatabaseLeavesBlank() throws {
        let fixture = try MailFixture()
        let base = fixture.database
        let labelled = MailDatabase(indexPath: base.indexPath, root: base.root, accountsPath: base.accountsPath, accountLabels: { [fixture.accountB.lowercased(): "Gmail"] })

        let accounts = Set(try labelled.mailboxes().map { $0.account })

        XCTAssertTrue(accounts.contains("Gmail"))
        XCTAssertFalse(accounts.contains("account-bbbbbbbb"))
        XCTAssertTrue(accounts.contains("Work"))
    }

    func testConfiguredLabelWinsOverTheSystemName() throws {
        let fixture = try MailFixture()
        let base = fixture.database
        let labelled = MailDatabase(indexPath: base.indexPath, root: base.root, accountsPath: base.accountsPath, accountLabels: { [fixture.accountA: "Renamed"] })

        let accounts = Set(try labelled.mailboxes().map { $0.account })

        XCTAssertTrue(accounts.contains("Renamed"))
        XCTAssertFalse(accounts.contains("Work"))
    }

    private func handler(defaultAccount: String?, runner: RecordingRunner, confirmer: FixedConfirmer) -> MCPHandler {
        var config = Config()
        config.enabledTools.insert("mail_send")
        config.defaultSendAccount = defaultAccount

        let store = ConfigStore(config: config)

        return MCPHandler(tools: Registry.makeTools(runner: runner, confirmer: confirmer, config: store), config: store, audit: AuditLog(url: nil))
    }

    private let body = #"{"to":["bob@example.com"],"subject":"Hi","body":"x"}"#

    func testDefaultSendAccountIsShownInTheDialogAndUsedForSending() async throws {
        let runner = RecordingRunner()
        let confirmer = FixedConfirmer(.approved)

        _ = try await call(handler(defaultAccount: "me@example.com", runner: runner, confirmer: confirmer), "mail_send", body)

        XCTAssertTrue(confirmer.requests[0].rendered.contains("From: me@example.com"))

        let sent = try JSONDecoder().decode(JSONValue.self, from: Data(runner.calls[0].args[0].utf8))

        XCTAssertEqual(sent["from"], "me@example.com")
    }

    func testExplicitFromBeatsTheDefaultAndNoDefaultSaysMailsDefault() async throws {
        let runner = RecordingRunner()
        let confirmer = FixedConfirmer(.approved)
        let withDefault = handler(defaultAccount: "me@example.com", runner: runner, confirmer: confirmer)

        _ = try await call(withDefault, "mail_send", #"{"to":["bob@example.com"],"from":"other@example.com","subject":"Hi","body":"x"}"#)

        XCTAssertTrue(confirmer.requests[0].rendered.contains("From: other@example.com"))

        let plainConfirmer = FixedConfirmer(.approved)

        _ = try await call(handler(defaultAccount: nil, runner: RecordingRunner(), confirmer: plainConfirmer), "mail_send", body)

        XCTAssertTrue(plainConfirmer.requests[0].rendered.contains("From: Mail's default account"))
    }

    func testInvalidConfiguredDefaultIsIgnoredNotSentToMail() async throws {
        let runner = RecordingRunner()
        let confirmer = FixedConfirmer(.approved)

        _ = try await call(handler(defaultAccount: "not an address\"; evil", runner: runner, confirmer: confirmer), "mail_send", body)

        let sent = try JSONDecoder().decode(JSONValue.self, from: Data(runner.calls[0].args[0].utf8))

        XCTAssertEqual(sent["from"], .null)
    }
}
