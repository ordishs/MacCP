import CryptoKit
import Foundation

public enum Outcome: String, Sendable {
    case ok
    case error
    case denied
    case timeout
    case blocked
}

public final class AuditLog: @unchecked Sendable {
    private let queue = DispatchQueue(label: "maccp.audit")
    private let url: URL?

    public init(url: URL?) {
        self.url = url
    }

    public func record(tool: String, tier: Tier, args: JSONValue, outcome: Outcome, detail: String? = nil, client: String? = nil) {
        guard let url else { return }

        var entry: [String: JSONValue] = [
            "ts": .string(ISO8601DateFormatter().string(from: Date())),
            "tool": .string(tool),
            "tier": .string(tier.rawValue),
            "args": args,
            "outcome": .string(outcome.rawValue)
        ]

        if let client {
            entry["client"] = .string(client)
        }

        if let detail {
            entry["detail"] = .string(detail)
        }

        queue.sync {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]

            guard var line = try? encoder.encode(JSONValue.object(entry)) else { return }
            line.append(0x0A)

            let manager = FileManager.default

            if !manager.fileExists(atPath: url.path) {
                try? manager.createDirectory(
                    at: url.deletingLastPathComponent(),
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
                manager.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
            }

            guard let handle = try? FileHandle(forWritingTo: url) else { return }

            defer { try? handle.close() }

            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: line)
        }
    }

    public static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
