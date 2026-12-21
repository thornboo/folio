import CoreFoundation
import Foundation

struct MailMessage: Sendable {
    struct Attachment: Sendable {
        let filename: String
        let mediaType: String
        let data: Data
    }

    let subject: String
    let sender: String
    let plainText: String?
    let html: String?
    let attachments: [Attachment]
}

/// Parses a local message as inert bytes. Header values are display metadata, never proof of origin.
enum MailMIME {
    static let maxBytes = 24 * 1_024 * 1_024

    private enum Failure: LocalizedError {
        case limit, invalid, encoding

        var errorDescription: String? {
            switch self {
            case .limit: "邮件过大或内容过多，请单独导入账单附件。"
            case .invalid: "邮件格式不完整或不支持，请重新导出原始邮件或单独导入附件。"
            case .encoding: "无法解码邮件内容，请检查邮件编码或单独导入账单附件。"
            }
        }
    }

    /// IMAP returns only the requested header fields, without any MIME payload.
    static func envelope(_ data: Data) throws -> (subject: String, sender: String, date: Date?) {
        let (fields, _) = try splitHeaders(data)
        var date: Date?
        if let value = fields["date"], value.utf8.count <= 96 {
            let format = DateFormatter()
            format.locale = Locale(identifier: "en_US_POSIX")
            format.dateFormat = value.contains(",") ? "EEE, d MMM yyyy HH:mm:ss Z" : "d MMM yyyy HH:mm:ss Z"
            date = format.date(from: value)
        }
        return (try decodedHeader(fields["subject"] ?? ""), try decodedHeader(fields["from"] ?? ""), date)
    }

    static func decode(_ data: Data) throws -> MailMessage {
        guard data.count <= maxBytes else { throw Failure.limit }
        var reader = Reader()
        try reader.read(data, depth: 0)
        return MailMessage(
            subject: reader.subject, sender: reader.sender, plainText: reader.plainText, html: reader.html,
            attachments: reader.attachments)
    }

    private struct Reader {
        var subject = ""
        var sender = ""
        var plainText: String?
        var html: String?
        var attachments: [MailMessage.Attachment] = []
        var count = 0

        mutating func read(_ data: Data, depth: Int) throws {
            count += 1
            guard depth <= 6, count <= 48 else { throw Failure.limit }
            let (fields, payload) = try splitHeaders(data)
            if depth == 0 {
                guard !fields.isEmpty else { throw Failure.invalid }
                subject = try decodedHeader(fields["subject"] ?? "")
                sender = try decodedHeader(fields["from"] ?? "")
            }
            let type = try Field(fields["content-type"] ?? "text/plain")
            let disposition = try Field(fields["content-disposition"] ?? "")
            let encoding = fields["content-transfer-encoding"]?.lowercased() ?? "7bit"
            if type.kind.hasPrefix("multipart/") {
                guard ["multipart/mixed", "multipart/alternative", "multipart/related"].contains(type.kind),
                    ["7bit", "8bit", "binary"].contains(encoding),
                    let boundary = type.parameters["boundary"]
                else { throw Failure.invalid }
                for child in try parts(payload, boundary: boundary) {
                    try read(child, depth: depth + 1)
                }
                return
            }
            if type.kind.hasPrefix("image/"), disposition.kind != "attachment" { return }
            let name = try disposition.filename("filename") ?? type.filename("name")
            let bytes = try decodedPayload(payload, encoding: encoding)
            if name == nil, disposition.kind != "attachment", type.kind == "text/plain" || type.kind == "text/html" {
                guard bytes.count <= 2 * 1_024 * 1_024 else { throw Failure.limit }
                let body = try text(bytes, charset: type.parameters["charset"])
                if type.kind == "text/plain" {
                    guard plainText == nil || plainText == body else { throw Failure.invalid }
                    plainText = body
                } else {
                    guard html == nil || html == body else { throw Failure.invalid }
                    html = body
                }
            } else {
                guard attachments.count < 24, bytes.count <= 16 * 1_024 * 1_024 else { throw Failure.limit }
                attachments.append(
                    .init(filename: name ?? "附件-\(attachments.count + 1)", mediaType: type.kind, data: bytes))
            }
        }
    }

    private static func splitHeaders(_ data: Data) throws -> ([String: String], Data) {
        var fields: [String: String] = [:]
        var lines: [String] = []
        let prefix = data.prefix(64 * 1_024)
        var start = prefix.startIndex
        while let lf = prefix[start...].firstIndex(of: 10) {
            let line = prefix[start..<lf]
            let content = line.last == 13 ? line.dropLast() : line
            start = lf + 1
            if content.isEmpty {
                for line in lines {
                    guard let colon = line.firstIndex(of: ":") else { throw Failure.invalid }
                    let key = line[..<colon].lowercased()
                    guard
                        ["subject", "from", "date", "content-type", "content-disposition", "content-transfer-encoding"]
                            .contains(key)
                    else { continue }
                    guard fields[key] == nil else { throw Failure.invalid }
                    fields[key] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                }
                return (fields, data[start...])
            }
            guard lines.count < 512 else { throw Failure.limit }
            let value = try text(content, charset: nil)
            if content.first == 32 || content.first == 9 {
                guard !lines.isEmpty else { throw Failure.invalid }
                lines[lines.count - 1] += " " + value.trimmingCharacters(in: .whitespaces)
            } else {
                lines.append(value)
            }
        }
        throw Failure.invalid
    }

    /// A delimiter owns the preceding CRLF. Do not normalize line endings in binary attachment data.
    private static func parts(_ data: Data, boundary: String) throws -> [Data] {
        guard (1...70).contains(boundary.utf8.count), boundary.utf8.allSatisfy({ (32...126).contains($0) }) else {
            throw Failure.invalid
        }
        let marker = Data("--\(boundary)".utf8)
        var result: [Data] = []
        var start: Int?
        var cursor = data.startIndex
        var candidates = 0
        while let hit = data.range(of: marker, in: cursor..<data.endIndex) {
            candidates += 1
            guard candidates <= 1_024 else { throw Failure.limit }
            cursor = hit.upperBound
            guard hit.lowerBound == data.startIndex || data[hit.lowerBound - 1] == 10 else { continue }
            let closing = data[cursor...].starts(with: [45, 45])
            if closing { cursor += 2 }
            while cursor < data.endIndex, data[cursor] == 32 || data[cursor] == 9 { cursor += 1 }
            if cursor < data.endIndex, data[cursor] == 13 { cursor += 1 }
            guard cursor == data.endIndex || data[cursor] == 10 else { continue }
            if let start {
                guard result.count < 48 else { throw Failure.limit }
                var end = hit.lowerBound - 1
                guard end >= start else { throw Failure.invalid }
                if end > start, data[end - 1] == 13 { end -= 1 }
                result.append(data[start..<end])
            }
            if closing {
                guard !result.isEmpty else { throw Failure.invalid }
                return result
            }
            guard cursor < data.endIndex else { throw Failure.invalid }
            cursor += 1
            start = cursor
        }
        throw Failure.invalid
    }

    private struct Field {
        let kind: String
        var parameters: [String: String] = [:]

        init(_ raw: String) throws {
            var quoted = false
            let pieces = raw.split(omittingEmptySubsequences: false) { character in
                if character == "\"" { quoted.toggle() }
                return !quoted && character == ";"
            }
            guard !quoted, let first = pieces.first else { throw Failure.invalid }
            kind = first.trimmingCharacters(in: .whitespaces).lowercased()
            for piece in pieces.dropFirst() {
                guard let equal = piece.firstIndex(of: "=") else { continue }
                let name = piece[..<equal].trimmingCharacters(in: .whitespaces).lowercased()
                var value = piece[piece.index(after: equal)...].trimmingCharacters(in: .whitespaces)
                if value.hasPrefix("\""), value.hasSuffix("\"") { value = String(value.dropFirst().dropLast()) }
                guard parameters[name] == nil else { throw Failure.invalid }
                parameters[name] = value
            }
        }

        func filename(_ key: String) throws -> String? {
            let raw: String
            if let extended = parameters[key + "*"] {
                let pieces = extended.split(separator: "'", maxSplits: 2, omittingEmptySubsequences: false)
                guard pieces.count == 3, pieces[0].lowercased() == "utf-8",
                    let decoded = String(pieces[2]).removingPercentEncoding
                else { throw Failure.encoding }
                raw = decoded
            } else if let value = parameters[key] {
                raw = try decodedHeader(value)
            } else {
                return nil
            }
            guard let name = raw.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last,
                name != ".", name != "..", name.utf8.count <= 512,
                !name.unicodeScalars.contains(where: {
                    $0.properties.isBidiControl || CharacterSet.controlCharacters.contains($0)
                })
            else { throw Failure.invalid }
            return String(name)
        }
    }

    private static func decodedHeader(_ value: String) throws -> String {
        var output = ""
        var cursor = value.startIndex
        for match in value.matches(of: #/=\?([^?\s]+)\?([BbQq])\?([^?\s]+)\?=/#) {
            let gap = value[cursor..<match.range.lowerBound]
            if cursor == value.startIndex || !gap.allSatisfy(\.isWhitespace) { output += gap }
            let isBase64 = match.2.lowercased() == "b"
            let word = isBase64 ? String(match.3) : match.3.replacingOccurrences(of: "_", with: " ")
            let bytes = try decodedPayload(Data(word.utf8), encoding: isBase64 ? "base64" : "quoted-printable")
            output += try text(bytes, charset: String(match.1))
            cursor = match.range.upperBound
        }
        output += value[cursor...]
        guard
            !output.unicodeScalars.contains(where: {
                $0.properties.isBidiControl || CharacterSet.controlCharacters.contains($0)
            })
        else { throw Failure.invalid }
        return output
    }

    private static func text(_ data: Data, charset: String?) throws -> String {
        let gb = CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        let chinese = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(gb))
        let result: String?
        switch charset?.lowercased() {
        case nil: result = String(data: data, encoding: .utf8) ?? String(data: data, encoding: chinese)
        case "utf-8", "utf8", "us-ascii": result = String(data: data, encoding: .utf8)
        case "gb18030", "gbk", "gb2312", "gb_2312-80": result = String(data: data, encoding: chinese)
        case "iso-8859-1": result = String(data: data, encoding: .isoLatin1)
        default: throw Failure.encoding
        }
        guard let result, !result.contains("\0"), !result.contains("\u{fffd}") else { throw Failure.encoding }
        return result
    }

    private static func decodedPayload(_ raw: Data, encoding: String) throws -> Data {
        switch encoding {
        case "7bit", "8bit", "binary": return Data(raw)
        case "base64":
            let packed: Data = raw.filter { $0 != 9 && $0 != 10 && $0 != 13 && $0 != 32 }
            guard packed.count.isMultiple(of: 4), !packed.dropLast(2).contains(61),
                let data = Data(base64Encoded: packed)
            else { throw Failure.encoding }
            return data
        case "quoted-printable":
            var output = Data()
            var index = raw.startIndex
            while index < raw.endIndex {
                let byte = raw[index]
                index += 1
                if byte != 61 {
                    output.append(byte)
                } else if raw[index...].starts(with: [13, 10]) {
                    index += 2
                } else if raw[index...].first == 10 {
                    index += 1
                } else {
                    guard index + 2 <= raw.endIndex, let high = hex(raw[index]), let low = hex(raw[index + 1])
                    else { throw Failure.encoding }
                    output.append(high * 16 + low)
                    index += 2
                }
            }
            return output
        default: throw Failure.encoding
        }
    }

    private static func hex(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 48...57: byte - 48
        case 65...70: byte - 55
        case 97...102: byte - 87
        default: nil
        }
    }
}
