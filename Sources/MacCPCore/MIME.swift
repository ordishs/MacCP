import Foundation

public struct MIMEContent: Equatable, Sendable {
    public var plain: String?
    public var html: String?
    public var attachments: [String]

    public var text: String? {
        if let plain, !plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return plain
        }

        return html.map { MIME.htmlToText($0) }
    }

    public var source: String {
        if let plain, !plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "text/plain"
        }

        return html == nil ? "none" : "text/html"
    }
}

public enum MIME {
    struct Part {
        var headers: [String: String]
        var body: Data

        var contentType: String { Self.mediaType(headers["content-type"]) }

        static func mediaType(_ value: String?) -> String {
            guard let value else { return "text/plain" }

            return value.split(separator: ";", maxSplits: 1).first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? "text/plain"
        }

        func parameter(_ header: String, _ name: String) -> String? {
            guard let value = headers[header] else { return nil }

            return MIME.parameter(value, name)
        }
    }

    static func parameter(_ header: String, _ name: String) -> String? {
        let segments = header.split(separator: ";").dropFirst()

        for segment in segments {
            guard let equals = segment.firstIndex(of: "=") else { continue }

            let key = segment[segment.startIndex..<equals].trimmingCharacters(in: .whitespaces).lowercased()

            guard key == name.lowercased() else { continue }

            var value = segment[segment.index(after: equals)...].trimmingCharacters(in: .whitespaces)

            if value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 {
                value = String(value.dropFirst().dropLast())
            }

            return value
        }

        return nil
    }

    public static func parse(_ message: Data) -> MIMEContent {
        var content = MIMEContent(plain: nil, html: nil, attachments: [])
        walk(parsePart(message), into: &content, depth: 0)

        return content
    }

    static func parsePart(_ data: Data) -> Part {
        let crlf = Data("\r\n\r\n".utf8)
        let lf = Data("\n\n".utf8)
        let crlfRange = data.range(of: crlf)
        let lfRange = data.range(of: lf)

        let split: Range<Data.Index>?

        if let crlfRange, let lfRange {
            split = crlfRange.lowerBound < lfRange.lowerBound ? crlfRange : lfRange
        } else {
            split = crlfRange ?? lfRange
        }

        guard let split else {
            return Part(headers: parseHeaders(String(decoding: data, as: UTF8.self)), body: Data())
        }

        let headerText = String(decoding: data[data.startIndex..<split.lowerBound], as: UTF8.self)

        return Part(headers: parseHeaders(headerText), body: data[split.upperBound...])
    }

    static func parseHeaders(_ text: String) -> [String: String] {
        var headers: [String: String] = [:]
        var name: String?
        var value = ""

        func flush() {
            if let name, headers[name] == nil {
                headers[name] = value.trimmingCharacters(in: .whitespaces)
            }
        }

        for rawLine in text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)

            if line.hasPrefix(" ") || line.hasPrefix("\t") {
                value += " " + line.trimmingCharacters(in: .whitespaces)

                continue
            }

            flush()

            guard let colon = line.firstIndex(of: ":") else {
                name = nil

                continue
            }

            name = line[line.startIndex..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            value = String(line[line.index(after: colon)...])
        }

        flush()

        return headers
    }

    static func walk(_ part: Part, into content: inout MIMEContent, depth: Int) {
        guard depth < 12 else { return }

        let type = part.contentType
        let disposition = (part.headers["content-disposition"] ?? "").lowercased()
        let filename = (part.parameter("content-disposition", "filename") ?? part.parameter("content-type", "name")).map(decodeEncodedWords)
        let isAttachment = disposition.hasPrefix("attachment") || (filename != nil && !type.hasPrefix("multipart/"))

        if type.hasPrefix("multipart/"), let boundary = part.parameter("content-type", "boundary") {
            for child in split(part.body, boundary: boundary) {
                walk(parsePart(child), into: &content, depth: depth + 1)
            }

            return
        }

        if isAttachment || type == "message/rfc822" {
            content.attachments.append(filename ?? type)

            return
        }

        guard type == "text/plain" || type == "text/html" else {
            if let filename {
                content.attachments.append(filename)
            }

            return
        }

        let decoded = decodeTransfer(part.body, encoding: part.headers["content-transfer-encoding"])
        let text = decodeText(decoded, charset: part.parameter("content-type", "charset"))

        if type == "text/plain" {
            content.plain = (content.plain.map { $0 + "\n\n" } ?? "") + text
        } else {
            content.html = (content.html.map { $0 + "\n" } ?? "") + text
        }
    }

    static func split(_ body: Data, boundary: String) -> [Data] {
        let marker = Data("--\(boundary)".utf8)
        var parts: [Data] = []
        var cursor = body.startIndex
        var start: Data.Index?

        while let found = body.range(of: marker, in: cursor..<body.endIndex) {
            if let start {
                var end = found.lowerBound

                if end > start, body[end - 1] == 0x0A { end -= 1 }
                if end > start, body[end - 1] == 0x0D { end -= 1 }

                parts.append(body[start..<end])
            }

            var after = found.upperBound

            if after + 1 < body.endIndex, body[after] == 0x2D, body[after + 1] == 0x2D {
                return parts
            }

            while after < body.endIndex, body[after] != 0x0A { after += 1 }

            after = min(after + 1, body.endIndex)
            start = after
            cursor = after
        }

        if let start, start < body.endIndex {
            parts.append(body[start..<body.endIndex])
        }

        return parts
    }

    static func decodeTransfer(_ data: Data, encoding: String?) -> Data {
        switch (encoding ?? "").lowercased().trimmingCharacters(in: .whitespaces) {
        case "base64":
            let cleaned = String(decoding: data, as: UTF8.self).filter { !$0.isWhitespace }

            return Data(base64Encoded: cleaned, options: .ignoreUnknownCharacters) ?? data
        case "quoted-printable":
            return decodeQuotedPrintable(data)
        default:
            return data
        }
    }

    static func decodeQuotedPrintable(_ data: Data) -> Data {
        var out = Data()
        let bytes = [UInt8](data)
        var index = 0

        func hex(_ byte: UInt8) -> UInt8? {
            switch byte {
            case 0x30...0x39: return byte - 0x30
            case 0x41...0x46: return byte - 0x41 + 10
            case 0x61...0x66: return byte - 0x61 + 10
            default: return nil
            }
        }

        while index < bytes.count {
            let byte = bytes[index]

            if byte == 0x3D {
                if index + 1 < bytes.count, bytes[index + 1] == 0x0A {
                    index += 2

                    continue
                }

                if index + 2 < bytes.count, bytes[index + 1] == 0x0D, bytes[index + 2] == 0x0A {
                    index += 3

                    continue
                }

                if index + 2 < bytes.count, let high = hex(bytes[index + 1]), let low = hex(bytes[index + 2]) {
                    out.append(high << 4 | low)
                    index += 3

                    continue
                }
            }

            out.append(byte)
            index += 1
        }

        return out
    }

    static func encoding(named charset: String?) -> String.Encoding {
        guard let charset, !charset.isEmpty else { return .utf8 }

        let cf = CFStringConvertIANACharSetNameToEncoding(charset as CFString)

        guard cf != kCFStringEncodingInvalidId else { return .utf8 }

        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
    }

    static func decodeText(_ data: Data, charset: String?) -> String {
        let encoding = encoding(named: charset)

        if let text = String(data: data, encoding: encoding) {
            return text
        }

        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
    }

    public static func decodeEncodedWords(_ text: String) -> String {
        guard text.contains("=?") else { return text }

        let pattern = #"=\?([^?\s]+)\?([bBqQ])\?([^?\s]*)\?="#

        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }

        let source = text as NSString
        var result = ""
        var last = 0
        var previousWasWord = false

        for match in regex.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            let gap = source.substring(with: NSRange(location: last, length: match.range.location - last))

            if !(previousWasWord && gap.trimmingCharacters(in: .whitespaces).isEmpty) {
                result += gap
            }

            let charset = source.substring(with: match.range(at: 1))
            let kind = source.substring(with: match.range(at: 2)).lowercased()
            let payload = source.substring(with: match.range(at: 3))

            if kind == "b", let data = Data(base64Encoded: payload) {
                result += decodeText(data, charset: charset)
            } else if kind == "q" {
                let underscored = Data(payload.replacingOccurrences(of: "_", with: " ").utf8)
                result += decodeText(decodeQuotedPrintable(underscored), charset: charset)
            } else {
                result += source.substring(with: match.range)
            }

            last = match.range.location + match.range.length
            previousWasWord = true
        }

        result += source.substring(from: last)

        return result
    }

    public static func htmlToText(_ html: String) -> String {
        var text = html

        for block in ["script", "style", "head"] {
            text = text.replacingOccurrences(of: "<\(block)[^>]*>[\\s\\S]*?</\(block)>", with: " ", options: [.regularExpression, .caseInsensitive])
        }

        text = text.replacingOccurrences(of: "<!--[\\s\\S]*?-->", with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: "<br\\s*/?>|</(p|div|tr|li|h[1-6]|table)>", with: "\n", options: [.regularExpression, .caseInsensitive])
        text = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        text = decodeEntities(text)
        text = text.replacingOccurrences(of: "[ \\t\\u{00A0}]+", with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: " ?\\n ?", with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: "\\n{3,}", with: "\n\n", options: .regularExpression)

        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }

        let named: [String: String] = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "ndash": "–", "mdash": "—", "hellip": "…", "rsquo": "’", "lsquo": "‘", "ldquo": "“", "rdquo": "”", "pound": "£", "euro": "€", "copy": "©"]
        let pattern = #"&(#[0-9]+|#[xX][0-9a-fA-F]+|[A-Za-z]+);"#

        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }

        let source = text as NSString
        var result = ""
        var last = 0

        for match in regex.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            result += source.substring(with: NSRange(location: last, length: match.range.location - last))

            let entity = source.substring(with: match.range(at: 1))
            var replacement: String?

            if entity.hasPrefix("#x") || entity.hasPrefix("#X") {
                replacement = UInt32(entity.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
            } else if entity.hasPrefix("#") {
                replacement = UInt32(entity.dropFirst(1)).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
            } else {
                replacement = named[entity.lowercased()]
            }

            result += replacement ?? source.substring(with: match.range)
            last = match.range.location + match.range.length
        }

        result += source.substring(from: last)

        return result
    }
}
