import Foundation
import Network

public final class MCPHTTPServer: @unchecked Sendable {
    public static let maxBodyBytes = 1_048_576
    public static let maxHeaderBytes = 16_384

    private let handler: MCPHandler
    private let clients: ClientStore
    private let requestedPort: UInt16
    private let queue = DispatchQueue(label: "maccp.http")
    private var listener: NWListener?
    private var boundPort: UInt16 = 0

    public init(handler: MCPHandler, clients: ClientStore, port: UInt16) {
        self.handler = handler
        self.clients = clients
        self.requestedPort = port
    }

    public var port: UInt16 { boundPort }

    public func start() async throws -> UInt16 {
        let parameters = NWParameters.tcp
        let port = NWEndpoint.Port(rawValue: requestedPort) ?? .any
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: port)

        let listener = try NWListener(using: parameters)
        self.listener = listener

        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }

        let resumed = LockedFlag()

        let bound: UInt16 = try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if !resumed.testAndSet() {
                        continuation.resume(returning: listener.port?.rawValue ?? 0)
                    }
                case .failed(let error):
                    if !resumed.testAndSet() {
                        continuation.resume(throwing: error)
                    }
                case .cancelled:
                    if !resumed.testAndSet() {
                        continuation.resume(throwing: ToolError("Listener cancelled before it started"))
                    }
                default:
                    break
                }
            }

            listener.start(queue: queue)
        }

        boundPort = bound

        return bound
    }

    public func stop() {
        listener?.cancel()
        listener = nil
    }

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)

        let timeout = DispatchWorkItem { connection.cancel() }
        queue.asyncAfter(deadline: .now() + 30, execute: timeout)

        receive(connection, buffer: Data(), timeout: timeout)
    }

    private func receive(_ connection: NWConnection, buffer: Data, timeout: DispatchWorkItem) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self else { return }

            var buffer = buffer

            if let data {
                buffer.append(data)
            }

            if error != nil {
                connection.cancel()

                return
            }

            switch HTTPRequest.parse(buffer) {
            case .needMore(let expectContinue):
                if buffer.count > Self.maxHeaderBytes + Self.maxBodyBytes || isComplete {
                    self.respond(connection, status: 413, body: nil, timeout: timeout)

                    return
                }

                if expectContinue {
                    connection.send(content: Data("HTTP/1.1 100 Continue\r\n\r\n".utf8), completion: .contentProcessed { _ in })
                }

                self.receive(connection, buffer: buffer, timeout: timeout)
            case .invalid(let status):
                self.respond(connection, status: status, body: nil, timeout: timeout)
            case .request(let request):
                Task {
                    let result = await self.route(request)
                    self.respond(connection, status: result.status, body: result.body, headers: result.headers, timeout: timeout)
                }
            }
        }
    }

    struct RouteResult {
        var status: Int
        var body: Data?
        var headers: [String: String] = [:]
    }

    func route(_ request: HTTPRequest) async -> RouteResult {
        let port = boundPort
        let allowedHosts: Set<String> = ["127.0.0.1:\(port)", "localhost:\(port)"]

        guard let host = request.headers["host"]?.lowercased(), allowedHosts.contains(host) else {
            return RouteResult(status: 403)
        }

        if let origin = request.headers["origin"] {
            let originHost = URL(string: origin)?.host?.lowercased()

            if originHost != "localhost" && originHost != "127.0.0.1" {
                return RouteResult(status: 403)
            }
        }

        let presented = request.headers["authorization"] ?? ""
        let prefix = "Bearer "

        guard presented.hasPrefix(prefix), let client = clients.authenticate(String(presented.dropFirst(prefix.count))) else {
            return RouteResult(status: 401, headers: ["WWW-Authenticate": "Bearer"])
        }

        guard request.path == "/mcp" else {
            return RouteResult(status: 404)
        }

        guard request.method == "POST" else {
            return RouteResult(status: 405, headers: ["Allow": "POST"])
        }

        guard let response = await handler.handle(request.body, client: client) else {
            return RouteResult(status: 202)
        }

        return RouteResult(status: 200, body: response, headers: ["Content-Type": "application/json"])
    }

    private func respond(_ connection: NWConnection, status: Int, body: Data?, headers: [String: String] = [:], timeout: DispatchWorkItem) {
        timeout.cancel()

        var head = "HTTP/1.1 \(status) \(HTTPRequest.reason(status))\r\n"

        for (key, value) in headers {
            head += "\(key): \(value)\r\n"
        }

        head += "Content-Length: \(body?.count ?? 0)\r\nConnection: close\r\n\r\n"

        var payload = Data(head.utf8)

        if let body {
            payload.append(body)
        }

        connection.send(content: payload, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [weak self] _ in
            self?.drain(connection)
        })

        queue.asyncAfter(deadline: .now() + 2) { connection.cancel() }
    }

    private func drain(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] _, _, isComplete, error in
            if isComplete || error != nil {
                connection.cancel()

                return
            }

            self?.drain(connection)
        }
    }

    static func constantTimeEqual(_ lhs: String, _ rhs: String) -> Bool {
        let left = Array(lhs.utf8)
        let right = Array(rhs.utf8)
        var difference = left.count ^ right.count

        for index in 0..<max(left.count, right.count) {
            let a = index < left.count ? left[index] : 0
            let b = index < right.count ? right[index] : 0
            difference |= Int(a ^ b)
        }

        return difference == 0
    }
}

extension LockedFlag {
    func testAndSet() -> Bool {
        let was = value
        set()

        return was
    }
}

struct HTTPRequest {
    enum ParseResult {
        case needMore(expectContinue: Bool)
        case invalid(Int)
        case request(HTTPRequest)
    }

    let method: String
    let path: String
    let headers: [String: String]
    let body: Data

    static func parse(_ data: Data) -> ParseResult {
        let separator = Data("\r\n\r\n".utf8)

        guard let range = data.range(of: separator) else {
            return data.count > MCPHTTPServer.maxHeaderBytes ? .invalid(431) : .needMore(expectContinue: false)
        }

        let head = String(decoding: data[data.startIndex..<range.lowerBound], as: UTF8.self)
        let lines = head.components(separatedBy: "\r\n")
        let requestLine = lines[0].split(separator: " ", omittingEmptySubsequences: true)

        guard requestLine.count == 3, requestLine[2].hasPrefix("HTTP/1.") else {
            return .invalid(400)
        }

        var headers: [String: String] = [:]

        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { return .invalid(400) }

            let name = line[line.startIndex..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)

            if headers[name] != nil && (name == "host" || name == "content-length" || name == "authorization") {
                return .invalid(400)
            }

            headers[name] = value
        }

        if headers["transfer-encoding"] != nil {
            return .invalid(501)
        }

        var length = 0

        if let raw = headers["content-length"] {
            guard let parsed = Int(raw), parsed >= 0 else { return .invalid(400) }

            length = parsed
        }

        if length > MCPHTTPServer.maxBodyBytes {
            return .invalid(413)
        }

        let bodyStart = range.upperBound
        let available = data.count - (bodyStart - data.startIndex)

        if available < length {
            return .needMore(expectContinue: headers["expect"]?.lowercased() == "100-continue" && available == 0)
        }

        let body = data[bodyStart..<(bodyStart + length)]

        return .request(HTTPRequest(method: String(requestLine[0]), path: String(requestLine[1]), headers: headers, body: Data(body)))
    }

    static func reason(_ status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 202: return "Accepted"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 413: return "Payload Too Large"
        case 431: return "Request Header Fields Too Large"
        case 501: return "Not Implemented"
        default: return "Error"
        }
    }
}
