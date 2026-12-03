import XCTest
@testable import MacCPCore

final class ScriptRunnerTests: XCTestCase {
    func testRunsJXAAndPassesArgumentsVerbatim() async throws {
        let source = "function run(argv) { return JSON.stringify({n: argv.length, first: argv[0]}); }"
        let tricky = #"quote " and ' and \ and $(id) and `id` and"# + "\nnewline"
        let output = try await OSAScriptRunner().runJXA(source, args: [tricky, "second"], timeout: 20)
        let value = try JSONDecoder().decode(JSONValue.self, from: Data(output.utf8))

        XCTAssertEqual(value["n"], 2)
        XCTAssertEqual(value["first"]?.string, tricky)
    }

    func testScriptErrorIsReported() async throws {
        do {
            _ = try await OSAScriptRunner().runJXA("function run(argv) { throw new Error('boom'); }", args: [], timeout: 20)
            XCTFail("expected an error")
        } catch let error as ToolError {
            XCTAssertTrue(error.message.contains("boom"), error.message)
        }
    }

    func testTimeoutKillsTheScript() async throws {
        let started = Date()

        do {
            _ = try await OSAScriptRunner().runJXA("function run(argv) { delay(30); return 'late'; }", args: [], timeout: 1)
            XCTFail("expected a timeout")
        } catch let error as ToolError {
            XCTAssertEqual(error.kind, .timeout)
        }

        XCTAssertLessThan(Date().timeIntervalSince(started), 10)
    }

    func testExplainsAutomationDenial() {
        XCTAssertTrue(OSAScriptRunner.explain("execution error: Not authorized to send Apple events to Mail. (-1743)").contains("Automation"))
    }
}
