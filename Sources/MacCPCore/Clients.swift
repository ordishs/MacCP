import Foundation
import Security

public struct Client: Codable, Equatable, Sendable {
    public var name: String
    public var token: String
    public var tools: Set<String>
    public var createdAt: Date

    public init(name: String, token: String, tools: Set<String>, createdAt: Date = Date()) {
        self.name = name
        self.token = token
        self.tools = tools
        self.createdAt = createdAt
    }
}

public enum TokenStore {
    public static func generate() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)

        guard status == errSecSuccess else {
            throw ToolError("Could not generate a random token (status \(status))")
        }

        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}

public final class ClientStore: @unchecked Sendable {
    public static let defaultClientName = "default"
    public static let maxNameLength = 40

    private let lock = NSLock()
    private var items: [Client]
    private let url: URL?

    public init(clients: [Client], url: URL? = nil) {
        self.items = clients
        self.url = url
    }

    public static func load(from url: URL, legacyTokenFile: URL? = nil, migrateTools: Set<String> = Config.defaultEnabledTools) throws -> ClientStore {
        let manager = FileManager.default

        if manager.fileExists(atPath: url.path) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601

            let clients = try decoder.decode([Client].self, from: Data(contentsOf: url))

            return ClientStore(clients: clients, url: url)
        }

        if let legacyTokenFile,
           let raw = try? String(contentsOf: legacyTokenFile, encoding: .utf8),
           raw.trimmingCharacters(in: .whitespacesAndNewlines).count >= 32
        {
            let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let store = ClientStore(clients: [Client(name: defaultClientName, token: token, tools: migrateTools)], url: url)

            try store.save()

            let reloaded = try ClientStore.load(from: url)

            if reloaded.all.first?.token == token {
                try? manager.removeItem(at: legacyTokenFile)
            }

            return reloaded
        }

        let store = ClientStore(clients: [Client(name: defaultClientName, token: try TokenStore.generate(), tools: Config.defaultEnabledTools)], url: url)

        try store.save()

        return store
    }

    public var all: [Client] {
        lock.withLock { items }
    }

    public func client(named name: String) -> Client? {
        lock.withLock { items.first { $0.name.caseInsensitiveCompare(name) == .orderedSame } }
    }

    public func authenticate(_ token: String) -> Client? {
        lock.withLock {
            var found: Client?

            for client in items where MCPHTTPServer.constantTimeEqual(client.token, token) {
                found = client
            }

            return found
        }
    }

    public static func validate(name: String) throws {
        let pattern = "^[A-Za-z0-9][A-Za-z0-9 ._-]{0,\(maxNameLength - 1)}$"

        guard name.range(of: pattern, options: .regularExpression) != nil, name == name.trimmingCharacters(in: .whitespaces) else {
            throw ToolError("A client name is 1 to \(maxNameLength) characters: letters, digits, space, dot, dash or underscore, starting with a letter or digit.")
        }
    }

    @discardableResult
    public func add(name: String, tools: Set<String> = Config.defaultEnabledTools) throws -> Client {
        try Self.validate(name: name)

        let client = try lock.withLock { () throws -> Client in
            guard !items.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
                throw ToolError("A client named \(name) already exists.")
            }

            let created = Client(name: name, token: try TokenStore.generate(), tools: tools)
            items.append(created)

            return created
        }

        try save()

        return client
    }

    public func remove(name: String) throws {
        try lock.withLock {
            guard let index = items.firstIndex(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
                throw ToolError("No client named \(name).")
            }

            items.remove(at: index)
        }

        try save()
    }

    @discardableResult
    public func rotate(name: String) throws -> Client {
        let client = try lock.withLock { () throws -> Client in
            guard let index = items.firstIndex(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
                throw ToolError("No client named \(name).")
            }

            items[index].token = try TokenStore.generate()

            return items[index]
        }

        try save()

        return client
    }

    public func setTool(client name: String, tool: String, enabled: Bool) throws {
        try lock.withLock {
            guard let index = items.firstIndex(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
                throw ToolError("No client named \(name).")
            }

            if enabled {
                items[index].tools.insert(tool)
            } else {
                items[index].tools.remove(tool)
            }
        }

        try save()
    }

    public func save() throws {
        guard let url else { return }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601

        let data = try encoder.encode(all)

        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
