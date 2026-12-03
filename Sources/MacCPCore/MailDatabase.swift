import Foundation
import SQLite3

public struct MailFilter: Sendable {
    public var mailboxID: Int?
    public var unreadOnly = false
    public var since: Date?
    public var subject: String?
    public var sender: String?
    public var preview: String?
    public var limit = 20
    public var inboxOnly = false

    public init() {}
}

public struct MailboxInfo: Sendable, Equatable {
    public let id: Int
    public let account: String
    public let path: String
    public let total: Int
    public let unread: Int
    public let url: String

    var leaf: String {
        path.split(separator: "/").last.map { String($0).lowercased() } ?? ""
    }

    var isJunkOrTrash: Bool {
        ["trash", "deleted items", "deleted messages", "junk", "junk email", "spam", "bin"].contains(leaf)
    }

    var isInbox: Bool {
        leaf == "inbox" && !path.contains("/")
    }
}

public struct MailDatabase: Sendable {
    public let indexPath: String
    public let root: String
    public let accountsPath: String?
    private let accountLabels: @Sendable () -> [String: String]

    public init(
        indexPath: String = NSHomeDirectory() + "/Library/Mail/V10/MailData/Envelope Index",
        root: String = NSHomeDirectory() + "/Library/Mail/V10",
        accountsPath: String? = NSHomeDirectory() + "/Library/Accounts/Accounts4.sqlite",
        accountLabels: @escaping @Sendable () -> [String: String] = { [:] }
    ) {
        self.indexPath = indexPath
        self.root = root
        self.accountsPath = accountsPath
        self.accountLabels = accountLabels
    }

    private var reader: SQLiteReader { SQLiteReader(path: indexPath, name: "Mail database") }

    func accountNames() -> [String: String] {
        var names: [String: String] = [:]

        for (identifier, label) in accountLabels() where !label.isEmpty {
            names[identifier.uppercased()] = label
        }

        guard let accountsPath else { return names }

        let accounts = SQLiteReader(path: accountsPath, name: "Accounts database")

        try? accounts.run("SELECT ZIDENTIFIER, ZACCOUNTDESCRIPTION, ZUSERNAME FROM ZACCOUNT WHERE ZIDENTIFIER IS NOT NULL", row: { statement in
            guard let identifier = SQLiteReader.text(statement, 0) else { return }

            let description = SQLiteReader.text(statement, 1) ?? ""
            let username = SQLiteReader.text(statement, 2) ?? ""

            let key = identifier.uppercased()

            if names[key] == nil {
                names[key] = description.isEmpty ? username : description
            }
        })

        return names
    }

    static func split(url: String) -> (host: String, path: String) {
        guard let components = URLComponents(string: url) else { return ("", url) }

        let host = components.host ?? ""
        let path = (components.percentEncodedPath.removingPercentEncoding ?? components.path).trimmingCharacters(in: CharacterSet(charactersIn: "/"))

        return (host, path)
    }

    func label(host: String, names: [String: String]) -> String {
        if let name = names[host.uppercased()], !name.isEmpty {
            return name
        }

        return "account-\(host.prefix(8).lowercased())"
    }

    public func mailboxes() throws -> [MailboxInfo] {
        let names = accountNames()
        var out: [MailboxInfo] = []

        try reader.run("SELECT ROWID, url, total_count, unread_count FROM mailboxes ORDER BY url", row: { statement in
            let url = SQLiteReader.text(statement, 1) ?? ""
            let parts = Self.split(url: url)

            out.append(MailboxInfo(
                id: Int(sqlite3_column_int64(statement, 0)),
                account: label(host: parts.host, names: names),
                path: parts.path,
                total: Int(sqlite3_column_int64(statement, 2)),
                unread: Int(sqlite3_column_int64(statement, 3)),
                url: url
            ))
        })

        return out
    }

    static func sender(address: String?, comment: String?) -> String {
        let address = address ?? "unknown"

        guard let comment, !comment.isEmpty, comment != address else { return address }

        return "\(comment) <\(address)>"
    }

    public func messages(_ filter: MailFilter) throws -> [JSONValue] {
        let boxes = try mailboxes()
        let byID = Dictionary(uniqueKeysWithValues: boxes.map { ($0.id, $0) })

        var scope: [Int]?

        if let id = filter.mailboxID {
            guard byID[id] != nil else {
                throw ToolError("No mailbox with mailbox_id \(id). Use mail_list_mailboxes.")
            }

            scope = [id]
        } else if filter.inboxOnly {
            scope = boxes.filter { $0.isInbox }.map { $0.id }
        } else {
            scope = boxes.filter { !$0.isJunkOrTrash }.map { $0.id }
        }

        guard let scope, !scope.isEmpty else { return [] }

        var conditions = ["m.deleted = 0", "m.mailbox IN (\(scope.map { _ in "?" }.joined(separator: ",")))"]
        var binders: [(OpaquePointer, Int32) -> Void] = scope.map { id in { sqlite3_bind_int64($0, $1, Int64(id)) } }

        if filter.unreadOnly {
            conditions.append("m.read = 0")
        }

        if let since = filter.since {
            let seconds = Int64(since.timeIntervalSince1970)
            conditions.append("m.date_received >= ?")
            binders.append { sqlite3_bind_int64($0, $1, seconds) }
        }

        if let subject = filter.subject {
            let pattern = "%" + SQLiteReader.escapeLike(subject) + "%"
            conditions.append("(COALESCE(m.subject_prefix, '') || s.subject) LIKE ? ESCAPE '\\'")
            binders.append { SQLiteReader.bind($0, $1, pattern) }
        }

        if let sender = filter.sender {
            let pattern = "%" + SQLiteReader.escapeLike(sender) + "%"
            conditions.append("(a.address LIKE ? ESCAPE '\\' OR a.comment LIKE ? ESCAPE '\\')")
            binders.append { SQLiteReader.bind($0, $1, pattern) }
            binders.append { SQLiteReader.bind($0, $1, pattern) }
        }

        if let preview = filter.preview {
            let pattern = "%" + SQLiteReader.escapeLike(preview) + "%"
            conditions.append("sm.summary LIKE ? ESCAPE '\\'")
            binders.append { SQLiteReader.bind($0, $1, pattern) }
        }

        let limit = filter.limit
        binders.append { sqlite3_bind_int($0, $1, Int32(limit)) }

        let sql = """
        SELECT m.ROWID, m.date_received, m.read, m.flagged, m.subject_prefix, s.subject, a.address, a.comment, m.mailbox, sm.summary
        FROM messages m
        JOIN subjects s ON s.ROWID = m.subject
        LEFT JOIN addresses a ON a.ROWID = m.sender
        LEFT JOIN summaries sm ON sm.ROWID = m.summary
        WHERE \(conditions.joined(separator: " AND "))
        ORDER BY m.date_received DESC
        LIMIT ?
        """

        let names = accountNames()
        var out: [JSONValue] = []

        try reader.run(sql, bind: { statement in
            for (index, binder) in binders.enumerated() {
                binder(statement, Int32(index + 1))
            }
        }, row: { statement in
            let box = byID[Int(sqlite3_column_int64(statement, 8))]
            let host = box.map { Self.split(url: $0.url).host } ?? ""
            let subject = (SQLiteReader.text(statement, 4) ?? "") + (SQLiteReader.text(statement, 5) ?? "")
            let preview = SQLiteReader.text(statement, 9).map { String(TextSafety.stripHidden($0).prefix(300)) }

            out.append([
                "id": .number(Double(sqlite3_column_int64(statement, 0))),
                "date": .string(TimeFormat.iso(Date(timeIntervalSince1970: Double(sqlite3_column_int64(statement, 1))))),
                "read": .bool(sqlite3_column_int(statement, 2) != 0),
                "flagged": .bool(sqlite3_column_int(statement, 3) != 0),
                "subject": .string(TextSafety.stripHidden(subject)),
                "from": .string(TextSafety.stripHidden(Self.sender(address: SQLiteReader.text(statement, 6), comment: SQLiteReader.text(statement, 7)))),
                "account": .string(label(host: host, names: names)),
                "mailbox": .string(box?.path ?? ""),
                "mailbox_id": .number(Double(box?.id ?? 0)),
                "preview": preview.map { .string($0) } ?? .null
            ])
        })

        return out
    }

    public func message(id: Int, maxChars: Int) throws -> JSONValue {
        let boxes = try mailboxes()
        let byID = Dictionary(uniqueKeysWithValues: boxes.map { ($0.id, $0) })
        let names = accountNames()
        var header: [String: JSONValue]?
        var mailboxURL = ""
        var mailboxID = 0

        let sql = """
        SELECT m.date_received, m.read, m.subject_prefix, s.subject, a.address, a.comment, m.mailbox, sm.summary
        FROM messages m
        JOIN subjects s ON s.ROWID = m.subject
        LEFT JOIN addresses a ON a.ROWID = m.sender
        LEFT JOIN summaries sm ON sm.ROWID = m.summary
        WHERE m.ROWID = ?1
        """

        try reader.run(sql, bind: { sqlite3_bind_int64($0, 1, Int64(id)) }, row: { statement in
            mailboxID = Int(sqlite3_column_int64(statement, 6))
            let box = byID[mailboxID]
            mailboxURL = box?.url ?? ""
            let host = Self.split(url: mailboxURL).host
            let subject = (SQLiteReader.text(statement, 2) ?? "") + (SQLiteReader.text(statement, 3) ?? "")

            header = [
                "id": .number(Double(id)),
                "date": .string(TimeFormat.iso(Date(timeIntervalSince1970: Double(sqlite3_column_int64(statement, 0))))),
                "read": .bool(sqlite3_column_int(statement, 1) != 0),
                "subject": .string(TextSafety.stripHidden(subject)),
                "from": .string(TextSafety.stripHidden(Self.sender(address: SQLiteReader.text(statement, 4), comment: SQLiteReader.text(statement, 5)))),
                "account": .string(label(host: host, names: names)),
                "mailbox": .string(box?.path ?? ""),
                "mailbox_id": .number(Double(mailboxID)),
                "preview": SQLiteReader.text(statement, 7).map { .string(String(TextSafety.stripHidden($0).prefix(300))) } ?? .null
            ]
        })

        guard var result = header else {
            throw ToolError("No message with id \(id)")
        }

        var to: [JSONValue] = []
        var cc: [JSONValue] = []

        try reader.run("""
        SELECT r.type, a.address, a.comment FROM recipients r JOIN addresses a ON a.ROWID = r.address
        WHERE r.message = ?1 ORDER BY r.type, r.position
        """, bind: { sqlite3_bind_int64($0, 1, Int64(id)) }, row: { statement in
            let entry = JSONValue.string(TextSafety.stripHidden(Self.sender(address: SQLiteReader.text(statement, 1), comment: SQLiteReader.text(statement, 2))))

            if sqlite3_column_int(statement, 0) == 1 {
                cc.append(entry)
            } else {
                to.append(entry)
            }
        })

        result["to"] = .array(to)
        result["cc"] = .array(cc)

        if let file = EmlxLocator.find(root: root, mailboxURL: mailboxURL, id: id), let raw = try? Data(contentsOf: file) {
            let content = MIME.parse(EmlxLocator.rfc822(from: raw))
            let body = TextSafety.stripHidden(content.text ?? "")

            result["bodyAvailable"] = .bool(!body.isEmpty)
            result["bodySource"] = .string(content.source)
            result["bodyChars"] = .number(Double(body.count))
            result["truncated"] = .bool(body.count > maxChars)
            result["body"] = .string(String(body.prefix(maxChars)))
            result["attachments"] = .array(content.attachments.map { .string(TextSafety.stripHidden($0)) })
            result["partialDownload"] = .bool(file.lastPathComponent.hasSuffix(".partial.emlx"))
        } else {
            result["bodyAvailable"] = .bool(false)
            result["bodySource"] = "none"
            result["note"] = "The message body is not stored on this Mac. Open the message in Mail to download it."
        }

        return .object(result)
    }
}

enum EmlxLocator {
    static func find(root: String, mailboxURL: String, id: Int) -> URL? {
        let parts = MailDatabase.split(url: mailboxURL)
        let manager = FileManager.default
        let rootURL = URL(fileURLWithPath: root, isDirectory: true)

        guard !parts.host.isEmpty,
              let accountDirectory = (try? manager.contentsOfDirectory(atPath: root))?.first(where: { $0.caseInsensitiveCompare(parts.host) == .orderedSame })
        else {
            return nil
        }

        var directory = rootURL.appendingPathComponent(accountDirectory, isDirectory: true)

        for component in parts.path.split(separator: "/") {
            directory.appendPathComponent(String(component) + ".mbox", isDirectory: true)
        }

        guard let stores = try? manager.contentsOfDirectory(atPath: directory.path) else { return nil }

        let shard = shardPath(for: id)
        let names = ["\(id).emlx", "\(id).partial.emlx"]

        for store in stores.sorted() {
            let data = directory.appendingPathComponent(store, isDirectory: true).appendingPathComponent("Data", isDirectory: true)

            guard manager.fileExists(atPath: data.path) else { continue }

            for name in names {
                let direct = data.appendingPathComponent(shard, isDirectory: true).appendingPathComponent("Messages", isDirectory: true).appendingPathComponent(name)

                if manager.fileExists(atPath: direct.path) {
                    return direct
                }
            }

            if let walker = manager.enumerator(at: data, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                for case let url as URL in walker where names.contains(url.lastPathComponent) {
                    return url
                }
            }
        }

        return nil
    }

    static func shardPath(for id: Int) -> String {
        let digits = String(id / 1000).reversed().map { String($0) }

        return id < 1000 ? "" : digits.joined(separator: "/")
    }

    static func rfc822(from raw: Data) -> Data {
        guard let newline = raw.firstIndex(of: 0x0A),
              let length = Int(String(decoding: raw[raw.startIndex..<newline], as: UTF8.self).trimmingCharacters(in: .whitespaces))
        else {
            return raw
        }

        let start = newline + 1
        let end = min(start + length, raw.endIndex)

        return raw[start..<end]
    }
}
