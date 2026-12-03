import XCTest
@testable import MacCPCore

final class MCPHandlerTests: XCTestCase {
    private func makeHandler(
        runner: RecordingRunner = RecordingRunner(),
        confirmer: Confirming = FixedConfirmer(.approved),
        config: Config = Config(),
        audit: URL? = nil
    ) -> (MCPHandler, ConfigStore) {
        let store = ConfigStore(config: config)
        let tools = Registry.makeTools(runner: runner, confirmer: confirmer, config: store, mail: try! MailFixture().database, messages: MessagesDatabase(path: "/nonexistent/chat.db"))

        return (MCPHandler(tools: tools, config: store, audit: AuditLog(url: audit)), store)
    }

    func testInitializeNegotiatesVersionAndAdvertisesTools() async throws {
        let (handler, _) = makeHandler()
        let response = try await rpc(handler, #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}"#)

        XCTAssertEqual(response?["id"], 1)
        XCTAssertEqual(response?["result"]?["protocolVersion"], "2025-03-26")
        XCTAssertEqual(response?["result"]?["serverInfo"]?["name"], "maccp")
        XCTAssertNotNil(response?["result"]?["capabilities"]?["tools"])
    }

    func testUnknownProtocolVersionFallsBackToLatest() async throws {
        let (handler, _) = makeHandler()
        let response = try await rpc(handler, #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"1999-01-01"}}"#)

        XCTAssertEqual(response?["result"]?["protocolVersion"], "2025-06-18")
    }

    func testNotificationGetsNoResponse() async throws {
        let (handler, _) = makeHandler()
        let response = try await rpc(handler, #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)

        XCTAssertNil(response)
    }

    func testMalformedJSONAndUnknownMethod() async throws {
        let (handler, _) = makeHandler()
        let parse = try await rpc(handler, "{not json")
        let unknown = try await rpc(handler, #"{"jsonrpc":"2.0","id":3,"method":"nope"}"#)
        let empty = try await rpc(handler, "[]")

        XCTAssertEqual(parse?["error"]?["code"], -32700)
        XCTAssertEqual(unknown?["error"]?["code"], -32601)
        XCTAssertEqual(empty?["error"]?["code"], -32600)
    }

    func testBatchReturnsOnlyRequestResponses() async throws {
        let (handler, _) = makeHandler()
        let response = try await rpc(handler, #"[{"jsonrpc":"2.0","id":1,"method":"ping"},{"jsonrpc":"2.0","method":"notifications/initialized"},{"jsonrpc":"2.0","id":2,"method":"ping"}]"#)

        XCTAssertEqual(response?.array?.count, 2)
    }

    func testToolsListShowsOnlyEnabledToolsAndHidesSendByDefault() async throws {
        let (handler, store) = makeHandler()
        let before = try await rpc(handler, #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#)
        let names = before?["result"]?["tools"]?.array?.compactMap { $0["name"]?.string } ?? []

        XCTAssertEqual(Set(names), Config.defaultEnabledTools)
        XCTAssertFalse(names.contains("mail_send"))

        try store.setEnabled("mail_send", true)

        let after = try await rpc(handler, #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#)
        let tool = after?["result"]?["tools"]?.array?.first { $0["name"] == "mail_send" }

        XCTAssertEqual(tool?["annotations"]?["readOnlyHint"], false)
        XCTAssertNotNil(tool?["inputSchema"]?["properties"]?["body"])
    }

    func testEveryReadToolIsAnnotatedReadOnly() async throws {
        let (handler, _) = makeHandler()
        let response = try await rpc(handler, #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#)

        for tool in response?["result"]?["tools"]?.array ?? [] {
            XCTAssertEqual(tool["annotations"]?["readOnlyHint"], true, tool["name"]?.string ?? "")
        }
    }

    func testDisabledToolCannotBeCalledEvenIfNameIsKnown() async throws {
        let runner = RecordingRunner()
        let (handler, _) = makeHandler(runner: runner)
        let response = try await call(handler, "mail_send", #"{"to":["a@example.com"],"subject":"s","body":"b"}"#)

        XCTAssertEqual(response["error"]?["code"], -32602)
        XCTAssertTrue(runner.calls.isEmpty)
    }

    func testReadingMailNeverInvokesAppleScript() async throws {
        let runner = RecordingRunner()
        let (handler, _) = makeHandler(runner: runner)

        for (tool, args) in [("mail_list_mailboxes", "{}"), ("mail_list_messages", "{}"), ("mail_search", #"{"query":"invoice"}"#), ("mail_read_message", #"{"id":1000}"#)] {
            let response = try await call(handler, tool, args)

            XCTAssertEqual(response["result"]?["isError"], false, tool)
        }

        XCTAssertTrue(runner.calls.isEmpty)
    }

    func testInvalidArgumentsAreToolErrorsNotCrashes() async throws {
        let (handler, _) = makeHandler()
        let tooMany = try await call(handler, "mail_list_messages", #"{"limit":1000}"#)
        let wrongType = try await call(handler, "mail_list_messages", #"{"limit":"ten"}"#)
        let badBox = try await call(handler, "mail_list_messages", #"{"mailbox_id":"iCloud"}"#)
        let badField = try await call(handler, "mail_search", #"{"query":"x","field":"password"}"#)
        let missingID = try await call(handler, "mail_read_message", #"{"mailbox":"INBOX"}"#)

        for response in [tooMany, wrongType, badBox, badField, missingID] {
            XCTAssertEqual(response["result"]?["isError"], true)
        }
    }

    func testMessagesToolReportsMissingFullDiskAccessClearly() async throws {
        let (handler, _) = makeHandler()
        let response = try await call(handler, "messages_recent", "{}")

        XCTAssertEqual(response["result"]?["isError"], true)
        XCTAssertTrue(response["result"]?["content"]?.array?[0]["text"]?.string?.contains("Full Disk Access") ?? false)
    }

    func testAuditLogRecordsCallsWithOutcome() async throws {
        let directory = try temporaryDirectory()
        let file = directory.appendingPathComponent("audit.jsonl")
        let runner = RecordingRunner()
        runner.reply = "[]"

        let (handler, _) = makeHandler(runner: runner, audit: file)

        _ = try await call(handler, "mail_list_mailboxes", "{}")
        _ = try await call(handler, "mail_send", "{}")

        let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")

        XCTAssertEqual(lines.count, 2)

        let first = try JSONDecoder().decode(JSONValue.self, from: Data(lines[0].utf8))
        let second = try JSONDecoder().decode(JSONValue.self, from: Data(lines[1].utf8))

        XCTAssertEqual(first["tool"], "mail_list_mailboxes")
        XCTAssertEqual(first["outcome"], "ok")
        XCTAssertEqual(second["outcome"], "blocked")

        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)

        XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o600)
    }
}
