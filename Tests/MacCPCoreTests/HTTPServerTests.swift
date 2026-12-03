import XCTest
@testable import MacCPCore

final class HTTPServerTests: XCTestCase {
    private var server: MCPHTTPServer!
    private var clients: ClientStore!
    private var port: UInt16 = 0
    private let token = "t0ken-" + String(repeating: "a", count: 40)

    override func setUp() async throws {
        let store = ConfigStore(config: Config())
        let tools = Registry.makeTools(runner: RecordingRunner(), confirmer: FixedConfirmer(.declined), config: store, messages: MessagesDatabase(path: "/nonexistent"))
        let handler = MCPHandler(tools: tools, config: store, audit: AuditLog(url: nil))

        clients = ClientStore(clients: [Client(name: "main", token: token, tools: Config.defaultEnabledTools)])
        server = MCPHTTPServer(handler: handler, clients: clients, port: 0)
        port = try await server.start()
    }

    override func tearDown() async throws {
        server.stop()
    }

    private func request(
        method: String = "POST",
        path: String = "/mcp",
        body: String? = #"{"jsonrpc":"2.0","id":1,"method":"ping"}"#,
        headers: [String: String] = [:],
        auth: String? = nil,
        host: String? = nil
    ) async throws -> (Int, String, HTTPURLResponse) {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!)
        request.httpMethod = method
        request.httpBody = body.map { Data($0.utf8) }

        if let host {
            request.setValue(host, forHTTPHeaderField: "Host")
        }

        request.setValue("Bearer \(auth ?? token)", forHTTPHeaderField: "Authorization")

        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10

        let (data, response) = try await URLSession(configuration: configuration).data(for: request)
        let http = response as! HTTPURLResponse

        return (http.statusCode, String(decoding: data, as: UTF8.self), http)
    }

    func testAuthorizedRequestGetsJSONRPCResponse() async throws {
        let (status, body, http) = try await request()

        XCTAssertEqual(status, 200)
        XCTAssertEqual(http.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertTrue(body.contains("\"result\""))
    }

    func testMissingAndWrongTokensAreRejected() async throws {
        var noAuth = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/mcp")!)
        noAuth.httpMethod = "POST"
        noAuth.httpBody = Data("{}".utf8)

        let (_, response) = try await URLSession.shared.data(for: noAuth)

        XCTAssertEqual((response as! HTTPURLResponse).statusCode, 401)

        let wrong = try await request(auth: "wrong")

        XCTAssertEqual(wrong.0, 401)
        XCTAssertEqual(wrong.2.value(forHTTPHeaderField: "WWW-Authenticate"), "Bearer")

        let prefix = try await request(auth: String(token.dropLast()))

        XCTAssertEqual(prefix.0, 401)
    }

    func testRebindingHostAndForeignOriginAreRejectedEvenWithValidToken() async throws {
        let host = try await request(host: "evil.example.com")
        let origin = try await request(headers: ["Origin": "https://evil.example.com"])
        let localOrigin = try await request(headers: ["Origin": "http://localhost:3000"])

        XCTAssertEqual(host.0, 403)
        XCTAssertEqual(origin.0, 403)
        XCTAssertEqual(localOrigin.0, 200)
    }

    func testWrongPathAndMethodAreRejected() async throws {
        let path = try await request(path: "/other")
        let get = try await request(method: "GET", body: nil)
        let delete = try await request(method: "DELETE", body: nil)

        XCTAssertEqual(path.0, 404)
        XCTAssertEqual(get.0, 405)
        XCTAssertEqual(delete.0, 405)
        XCTAssertEqual(get.2.value(forHTTPHeaderField: "Allow"), "POST")
    }

    func testNotificationReturns202WithNoBody() async throws {
        let (status, body, _) = try await request(body: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)

        XCTAssertEqual(status, 202)
        XCTAssertTrue(body.isEmpty)
    }

    func testOversizeBodyIsRejected() async throws {
        let big = String(repeating: "a", count: MCPHTTPServer.maxBodyBytes + 10)
        let (status, _, _) = try await request(body: big)

        XCTAssertEqual(status, 413)
    }

    func testLargeBodyUnderLimitSurvivesChunking() async throws {
        let text = String(repeating: "x", count: 300_000)
        let json = #"{"jsonrpc":"2.0","id":9,"method":"tools/call","params":{"name":"mail_search","arguments":{"query":"\#(text)"}}}"#
        let (status, body, _) = try await request(body: json)

        XCTAssertEqual(status, 200)
        XCTAssertTrue(body.contains("longer than 200 characters"), body)
    }

    func testListsToolsOverHTTP() async throws {
        let (status, body, _) = try await request(body: #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#)

        XCTAssertEqual(status, 200)
        XCTAssertTrue(body.contains("mail_list_messages"))
        XCTAssertFalse(body.contains("mail_send"))
    }

    func testListenerIsBoundToLoopbackOnly() throws {
        let output = try shell("/usr/sbin/lsof", ["-nP", "-iTCP:\(port)", "-sTCP:LISTEN"])

        XCTAssertTrue(output.contains("127.0.0.1:\(port)"), output)
        XCTAssertFalse(output.contains("*:\(port)"), output)
    }

    private func shell(_ path: String, _ args: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args

        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        process.waitUntilExit()

        return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    }

    func testConstantTimeCompare() {
        XCTAssertTrue(MCPHTTPServer.constantTimeEqual("abc", "abc"))
        XCTAssertFalse(MCPHTTPServer.constantTimeEqual("abc", "abd"))
        XCTAssertFalse(MCPHTTPServer.constantTimeEqual("abc", "abcd"))
        XCTAssertFalse(MCPHTTPServer.constantTimeEqual("", "a"))
    }
}
