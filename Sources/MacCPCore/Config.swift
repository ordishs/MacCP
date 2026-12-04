import Foundation
import Security

public struct Paths: Sendable {
    public let supportDirectory: URL
    public let logsDirectory: URL

    public init(supportDirectory: URL, logsDirectory: URL) {
        self.supportDirectory = supportDirectory
        self.logsDirectory = logsDirectory
    }

    public static var standard: Paths {
        let home = FileManager.default.homeDirectoryForCurrentUser

        return Paths(
            supportDirectory: home.appendingPathComponent("Library/Application Support/MacCP", isDirectory: true),
            logsDirectory: home.appendingPathComponent("Library/Logs/MacCP", isDirectory: true)
        )
    }

    public var configFile: URL { supportDirectory.appendingPathComponent("config.json") }
    public var tokenFile: URL { supportDirectory.appendingPathComponent("token") }
    public var clientsFile: URL { supportDirectory.appendingPathComponent("clients.json") }
    public var auditFile: URL { logsDirectory.appendingPathComponent("audit.jsonl") }
}

public struct Config: Codable, Equatable, Sendable {
    public static let defaultEnabledTools: Set<String> = [
        "mail_list_mailboxes",
        "mail_list_messages",
        "mail_read_message",
        "mail_search",
        "messages_list_chats",
        "messages_recent",
        "calendar_list_calendars",
        "calendar_list_events",
        "reminders_list"
    ]

    public var port: Int
    public var enabledTools: Set<String>
    public var sendRecipientAllowlist: [String]
    public var confirmTimeoutSeconds: Double
    public var maxSendPromptsPerHour: Int
    public var defaultSendAccount: String?
    public var accountLabels: [String: String]

    public init(
        port: Int = 7821,
        enabledTools: Set<String> = Config.defaultEnabledTools,
        sendRecipientAllowlist: [String] = [],
        confirmTimeoutSeconds: Double = 120,
        maxSendPromptsPerHour: Int = 10,
        defaultSendAccount: String? = nil,
        accountLabels: [String: String] = [:]
    ) {
        self.port = port
        self.enabledTools = enabledTools
        self.sendRecipientAllowlist = sendRecipientAllowlist
        self.confirmTimeoutSeconds = confirmTimeoutSeconds
        self.maxSendPromptsPerHour = maxSendPromptsPerHour
        self.defaultSendAccount = defaultSendAccount
        self.accountLabels = accountLabels
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = Config()

        port = try container.decodeIfPresent(Int.self, forKey: .port) ?? defaults.port
        enabledTools = try container.decodeIfPresent(Set<String>.self, forKey: .enabledTools) ?? defaults.enabledTools
        sendRecipientAllowlist = try container.decodeIfPresent([String].self, forKey: .sendRecipientAllowlist) ?? defaults.sendRecipientAllowlist
        confirmTimeoutSeconds = try container.decodeIfPresent(Double.self, forKey: .confirmTimeoutSeconds) ?? defaults.confirmTimeoutSeconds
        maxSendPromptsPerHour = try container.decodeIfPresent(Int.self, forKey: .maxSendPromptsPerHour) ?? defaults.maxSendPromptsPerHour
        defaultSendAccount = try container.decodeIfPresent(String.self, forKey: .defaultSendAccount)
        accountLabels = try container.decodeIfPresent([String: String].self, forKey: .accountLabels) ?? defaults.accountLabels
    }
}

public final class ConfigStore: @unchecked Sendable {
    private let lock = NSLock()
    private var config: Config
    private let url: URL?

    public init(config: Config, url: URL? = nil) {
        self.config = config
        self.url = url
    }

    public static func load(from url: URL) throws -> ConfigStore {
        guard FileManager.default.fileExists(atPath: url.path) else {
            let store = ConfigStore(config: Config(), url: url)
            try store.save()

            return store
        }

        let data = try Data(contentsOf: url)
        let config = try JSONDecoder().decode(Config.self, from: data)

        return ConfigStore(config: config, url: url)
    }

    public var current: Config {
        lock.lock()
        defer { lock.unlock() }

        return config
    }

    public func isEnabled(_ tool: String) -> Bool {
        current.enabledTools.contains(tool)
    }

    public func setEnabled(_ tool: String, _ enabled: Bool) throws {
        lock.lock()

        if enabled {
            config.enabledTools.insert(tool)
        } else {
            config.enabledTools.remove(tool)
        }

        lock.unlock()

        try save()
    }

    public func save() throws {
        guard let url else { return }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

        let data = try encoder.encode(current)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
