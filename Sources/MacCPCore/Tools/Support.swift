import Foundation

enum Args {
    static func string(_ args: [String: JSONValue], _ key: String, maxLength: Int = 1000) throws -> String? {
        guard let value = args[key], value != .null else { return nil }

        guard let text = value.string else {
            throw ToolError("\(key) must be a string")
        }

        guard text.count <= maxLength else {
            throw ToolError("\(key) is longer than \(maxLength) characters")
        }

        return text
    }

    static func requiredString(_ args: [String: JSONValue], _ key: String, maxLength: Int = 1000) throws -> String {
        guard let text = try string(args, key, maxLength: maxLength), !text.isEmpty else {
            throw ToolError("\(key) is required")
        }

        return text
    }

    static func int(_ args: [String: JSONValue], _ key: String, default fallback: Int, range: ClosedRange<Int>) throws -> Int {
        guard let value = args[key], value != .null else { return fallback }

        guard let number = value.int else {
            throw ToolError("\(key) must be an integer")
        }

        guard range.contains(number) else {
            throw ToolError("\(key) must be between \(range.lowerBound) and \(range.upperBound)")
        }

        return number
    }

    static func bool(_ args: [String: JSONValue], _ key: String, default fallback: Bool) throws -> Bool {
        guard let value = args[key], value != .null else { return fallback }

        guard let flag = value.bool else {
            throw ToolError("\(key) must be a boolean")
        }

        return flag
    }

    static func stringList(_ args: [String: JSONValue], _ key: String, maxCount: Int) throws -> [String] {
        guard let value = args[key], value != .null else { return [] }

        guard let items = value.array else {
            throw ToolError("\(key) must be an array of strings")
        }

        guard items.count <= maxCount else {
            throw ToolError("\(key) has more than \(maxCount) entries")
        }

        return try items.map {
            guard let text = $0.string else {
                throw ToolError("\(key) must be an array of strings")
            }

            return text
        }
    }
}

enum JSONOut {
    static func string(_ value: JSONValue) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]

        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }
}

enum Schema {
    static func object(_ properties: [String: JSONValue], required: [String] = []) -> JSONValue {
        [
            "type": "object",
            "properties": .object(properties),
            "required": .array(required.map { .string($0) }),
            "additionalProperties": false
        ]
    }

    static func string(_ description: String) -> JSONValue {
        ["type": "string", "description": .string(description)]
    }

    static func integer(_ description: String, minimum: Int, maximum: Int) -> JSONValue {
        ["type": "integer", "description": .string(description), "minimum": .number(Double(minimum)), "maximum": .number(Double(maximum))]
    }

    static func boolean(_ description: String) -> JSONValue {
        ["type": "boolean", "description": .string(description)]
    }

    static func stringArray(_ description: String) -> JSONValue {
        ["type": "array", "items": ["type": "string"], "description": .string(description)]
    }
}

enum TimeFormat {
    nonisolated(unsafe) static var zone: TimeZone?

    static var activeZone: TimeZone { zone ?? .current }

    static func iso(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = activeZone
        formatter.formatOptions = [.withInternetDateTime]

        return formatter.string(from: date)
    }

    static var description: String {
        let offset = activeZone.secondsFromGMT()
        let sign = offset < 0 ? "-" : "+"
        let hours = abs(offset) / 3600
        let minutes = (abs(offset) % 3600) / 60

        return "\(activeZone.identifier) (UTC\(sign)\(String(format: "%02d:%02d", hours, minutes)) now)"
    }
}

enum TextSafety {
    static func stripHidden(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { scalar in
            switch scalar.value {
            case 0x200B...0x200F, 0x202A...0x202E, 0x2060...0x2064, 0x2066...0x2069, 0xFEFF:
                return false
            case 0x00...0x08, 0x0B, 0x0C, 0x0E...0x1F, 0x7F:
                return false
            default:
                return true
            }
        }))
    }

    static func hasHiddenCharacters(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x200B...0x200F, 0x202A...0x202E, 0x2060...0x2064, 0x2066...0x2069, 0xFEFF:
                return true
            case 0x00...0x08, 0x0B, 0x0C, 0x0E...0x1F, 0x7F:
                return true
            default:
                continue
            }
        }

        return false
    }
}
