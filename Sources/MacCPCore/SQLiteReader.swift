import Foundation
import SQLite3

struct SQLiteReader: Sendable {
    let path: String
    let name: String

    static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    func open() throws -> OpaquePointer {
        var handle: OpaquePointer?
        let result = sqlite3_open_v2(path, &handle, SQLITE_OPEN_READONLY, nil)

        guard result == SQLITE_OK, let handle else {
            if let handle { sqlite3_close(handle) }

            throw ToolError("Cannot open the \(name). Grant MacCP Full Disk Access in System Settings > Privacy & Security, then restart MacCP. (sqlite code \(result))")
        }

        sqlite3_busy_timeout(handle, 3000)

        return handle
    }

    func run(_ sql: String, bind: (OpaquePointer) -> Void = { _ in }, row: (OpaquePointer) -> Void) throws {
        let db = try open()

        defer { sqlite3_close(db) }

        var statement: OpaquePointer?
        let prepared = sqlite3_prepare_v2(db, sql, -1, &statement, nil)

        guard prepared == SQLITE_OK, let statement else {
            let message = String(cString: sqlite3_errmsg(db))

            throw ToolError("\(name) query failed: \(message). Full Disk Access may be missing.")
        }

        defer { sqlite3_finalize(statement) }

        bind(statement)

        while true {
            let step = sqlite3_step(statement)

            if step == SQLITE_ROW {
                row(statement)
            } else if step == SQLITE_DONE {
                break
            } else {
                throw ToolError("\(name) read failed: \(String(cString: sqlite3_errmsg(db)))")
            }
        }
    }

    static func text(_ statement: OpaquePointer, _ column: Int32) -> String? {
        guard let pointer = sqlite3_column_text(statement, column) else { return nil }

        return String(cString: pointer)
    }

    static func bind(_ statement: OpaquePointer, _ index: Int32, _ value: String?) {
        if let value {
            sqlite3_bind_text(statement, index, value, -1, transient)
        } else {
            sqlite3_bind_null(statement, index)
        }
    }

    static func escapeLike(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_")
    }
}
