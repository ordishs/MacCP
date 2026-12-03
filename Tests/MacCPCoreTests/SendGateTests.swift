import XCTest
@testable import MacCPCore

final class SendGateTests: XCTestCase {
    private func makeHandler(
        confirmer: Confirming,
        runner: RecordingRunner,
        allowlist: [String] = [],
        limit: Int = 10,
        audit: URL? = nil
    ) -> MCPHandler {
        var config = Config()
        config.enabledTools.insert("mail_send")
        config.sendRecipientAllowlist = allowlist
        config.maxSendPromptsPerHour = limit

        let store = ConfigStore(config: config)
        let tools = Registry.makeTools(runner: runner, confirmer: confirmer, config: store)

        return MCPHandler(tools: tools, config: store, audit: AuditLog(url: audit))
    }

    private let valid = #"{"to":["bob@example.com"],"cc":["amy@example.org"],"subject":"Hello","body":"Line one\nLine two"}"#

    private func text(_ response: JSONValue) -> String {
        response["result"]?["content"]?.array?[0]["text"]?.string ?? ""
    }

    func testApprovedSendShowsExactContentThenRunsScriptWithSameValues() async throws {
        let runner = RecordingRunner()
        let confirmer = FixedConfirmer(.approved)
        let handler = makeHandler(confirmer: confirmer, runner: runner)

        let response = try await call(handler, "mail_send", valid)

        XCTAssertEqual(response["result"]?["isError"], false)
        XCTAssertEqual(confirmer.requests.count, 1)

        let shown = confirmer.requests[0].rendered

        XCTAssertTrue(shown.contains("To: bob@example.com"))
        XCTAssertTrue(shown.contains("Cc: amy@example.org"))
        XCTAssertTrue(shown.contains("Subject: Hello"))
        XCTAssertTrue(shown.hasSuffix("Line one\nLine two"))

        XCTAssertEqual(runner.calls.count, 1)

        let sent = try JSONDecoder().decode(JSONValue.self, from: Data(runner.calls[0].args[0].utf8))

        XCTAssertEqual(sent["to"], ["bob@example.com"])
        XCTAssertEqual(sent["cc"], ["amy@example.org"])
        XCTAssertEqual(sent["subject"], "Hello")
        XCTAssertEqual(sent["body"], "Line one\nLine two")
    }

    func testDeclinedSendNeverReachesMail() async throws {
        let runner = RecordingRunner()
        let handler = makeHandler(confirmer: FixedConfirmer(.declined), runner: runner)
        let response = try await call(handler, "mail_send", valid)

        XCTAssertEqual(response["result"]?["isError"], true)
        XCTAssertTrue(text(response).contains("declined"))
        XCTAssertTrue(runner.calls.isEmpty)
    }

    func testTimeoutNeverReachesMail() async throws {
        let runner = RecordingRunner()
        let handler = makeHandler(confirmer: FixedConfirmer(.timedOut), runner: runner)
        let response = try await call(handler, "mail_send", valid)

        XCTAssertEqual(response["result"]?["isError"], true)
        XCTAssertTrue(text(response).contains("did not answer"))
        XCTAssertTrue(runner.calls.isEmpty)
    }

    func testInvalidInputIsRejectedBeforeAnyDialog() async throws {
        let cases = [
            #"{"to":[],"subject":"s","body":"b"}"#,
            #"{"subject":"s","body":"b"}"#,
            #"{"to":["not-an-address"],"subject":"s","body":"b"}"#,
            #"{"to":["Bob <bob@example.com>"],"subject":"s","body":"b"}"#,
            #"{"to":["bob@example.com\nBcc: evil@example.com"],"subject":"s","body":"b"}"#,
            #"{"to":["bob@example.com"],"subject":"line\nBcc: evil@example.com","body":"b"}"#,
            #"{"to":["bob@example.com"],"subject":"","body":"b"}"#,
            #"{"to":["bob@example.com"],"subject":"s","body":""}"#,
            #"{"to":["bob@example.com"],"subject":"inv‮isible","body":"b"}"#,
            #"{"to":["bob@example.com"],"subject":"s","body":"zero​width"}"#,
            #"{"to":["bob@example.com"],"subject":"s","body":"b","from":"x"}"#,
            #"{"to":"bob@example.com","subject":"s","body":"b"}"#
        ]

        for json in cases {
            let runner = RecordingRunner()
            let confirmer = FixedConfirmer(.approved)
            let handler = makeHandler(confirmer: confirmer, runner: runner)
            let response = try await call(handler, "mail_send", json)

            XCTAssertEqual(response["result"]?["isError"], true, json)
            XCTAssertTrue(confirmer.requests.isEmpty, json)
            XCTAssertTrue(runner.calls.isEmpty, json)
        }
    }

    func testTooManyRecipientsAndOversizeBodyAreRejected() async throws {
        let many = (0..<11).map { "\"u\($0)@example.com\"" }.joined(separator: ",")
        let huge = String(repeating: "a", count: 20_001)

        for json in [#"{"to":[\#(many)],"subject":"s","body":"b"}"#, #"{"to":["a@example.com"],"subject":"s","body":"\#(huge)"}"#] {
            let runner = RecordingRunner()
            let handler = makeHandler(confirmer: FixedConfirmer(.approved), runner: runner)
            let response = try await call(handler, "mail_send", json)

            XCTAssertEqual(response["result"]?["isError"], true)
            XCTAssertTrue(runner.calls.isEmpty)
        }
    }

    func testAllowlistBlocksOtherRecipientsWithoutAskingAndAllowsDomainRules() async throws {
        let runner = RecordingRunner()
        let confirmer = FixedConfirmer(.approved)
        let handler = makeHandler(confirmer: confirmer, runner: runner, allowlist: ["@example.com", "carol@other.net"])

        let blocked = try await call(handler, "mail_send", #"{"to":["bob@example.com"],"cc":["eve@evil.org"],"subject":"s","body":"b"}"#)

        XCTAssertEqual(blocked["result"]?["isError"], true)
        XCTAssertTrue(text(blocked).contains("eve@evil.org"))
        XCTAssertTrue(confirmer.requests.isEmpty)
        XCTAssertTrue(runner.calls.isEmpty)

        let suffixTrick = try await call(handler, "mail_send", #"{"to":["bob@notexample.com"],"subject":"s","body":"b"}"#)

        XCTAssertEqual(suffixTrick["result"]?["isError"], true)
        XCTAssertTrue(runner.calls.isEmpty)

        let allowed = try await call(handler, "mail_send", #"{"to":["BOB@Example.com","carol@other.net"],"subject":"s","body":"b"}"#)

        XCTAssertEqual(allowed["result"]?["isError"], false)
        XCTAssertEqual(runner.calls.count, 1)
    }

    func testRateLimitStopsPromptFlood() async throws {
        let runner = RecordingRunner()
        let confirmer = FixedConfirmer(.declined)
        let handler = makeHandler(confirmer: confirmer, runner: runner, limit: 2)

        for _ in 0..<2 {
            _ = try await call(handler, "mail_send", valid)
        }

        let third = try await call(handler, "mail_send", valid)

        XCTAssertEqual(confirmer.requests.count, 2)
        XCTAssertTrue(text(third).contains("Too many"))
    }

    func testAuditLogRedactsBodyButKeepsEnvelopeAndOutcomes() async throws {
        let directory = try temporaryDirectory()
        let file = directory.appendingPathComponent("audit.jsonl")
        let handler = makeHandler(confirmer: FixedConfirmer(.declined), runner: RecordingRunner(), audit: file)

        _ = try await call(handler, "mail_send", #"{"to":["bob@example.com"],"subject":"Hello","body":"TOP-SECRET-BODY"}"#)

        let raw = try String(contentsOf: file, encoding: .utf8)

        XCTAssertFalse(raw.contains("TOP-SECRET-BODY"))
        XCTAssertTrue(raw.contains("bob@example.com"))
        XCTAssertTrue(raw.contains(AuditLog.digest("TOP-SECRET-BODY")))
        XCTAssertTrue(raw.contains("\"outcome\":\"denied\""))
    }

    func testConcurrentSendsAreEachConfirmedIndependently() async throws {
        let runner = RecordingRunner()
        let confirmer = FixedConfirmer(.approved)
        let handler = makeHandler(confirmer: confirmer, runner: runner)

        await withTaskGroup(of: Void.self) { group in
            for index in 0..<5 {
                group.addTask {
                    _ = try? await call(handler, "mail_send", #"{"to":["u\#(index)@example.com"],"subject":"s\#(index)","body":"b"}"#)
                }
            }
        }

        XCTAssertEqual(confirmer.requests.count, 5)
        XCTAssertEqual(runner.calls.count, 5)
    }
}
