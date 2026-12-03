import Foundation
@testable import MacCPCore

let testClient = Client(name: "test", token: "test-token", tools: Config.defaultEnabledTools.union(["mail_send"]))

final class RecordingRunner: ScriptRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [(source: String, args: [String])] = []
    var reply = "ok"

    var calls: [(source: String, args: [String])] {
        lock.lock()
        defer { lock.unlock() }

        return recorded
    }

    func runJXA(_ source: String, args: [String], timeout: TimeInterval) async throws -> String {
        lock.withLock { recorded.append((source, args)) }

        return reply
    }
}

final class FixedConfirmer: Confirming, @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [ConfirmationRequest] = []
    let decision: ConfirmationDecision

    init(_ decision: ConfirmationDecision) {
        self.decision = decision
    }

    var requests: [ConfirmationRequest] {
        lock.lock()
        defer { lock.unlock() }

        return seen
    }

    func confirm(_ request: ConfirmationRequest, timeout: TimeInterval) async -> ConfirmationDecision {
        lock.withLock { seen.append(request) }

        return decision
    }
}

func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("maccp-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)

    return url
}

func rpc(_ handler: MCPHandler, _ json: String) async throws -> JSONValue? {
    guard let data = await handler.handle(Data(json.utf8), client: testClient) else { return nil }

    return try JSONDecoder().decode(JSONValue.self, from: data)
}

func call(_ handler: MCPHandler, _ name: String, _ arguments: String) async throws -> JSONValue {
    let json = #"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"\#(name)","arguments":\#(arguments)}}"#

    return try await rpc(handler, json)!
}
