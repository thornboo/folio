import Foundation

/// Reads a small subset of HTML as data. No web view, attribute values, remote
/// resources or instructions from the message are evaluated.
struct MailHTML: Sendable {
    let text: String
    let tables: [[[String]]]

    static func extract(_ html: String) throws -> MailHTML {
        guard html.utf8.count <= 4 * 1_024 * 1_024 else { throw ImportError.size }
        var reader = Reader()
        return try reader.read(html[...])
    }

    private struct LayoutError: LocalizedError {
        var errorDescription: String? { "邮件表格格式复杂或不完整，请核对原件或导入账单附件。" }
    }

    private struct Table {
        var rows = [[String]]()
        var row = [String]()
        var cell: String?
        var inRow = false
        var nested = false
        var merged = false
    }

    private struct Reader {
        var text = ""
        var tables = [[[String]]]()
        var stack = [Table]()
        var tags = 0

        mutating func read(_ source: Substring) throws -> MailHTML {
            var rest = source
            while let start = rest.firstIndex(of: "<") {
                tags += 1
                guard tags <= 300_000 else { throw ImportError.size }
                if tags.isMultiple(of: 256) { try Task.checkCancellation() }
                append(Self.decoded(rest[..<start]))
                rest = rest[start...]
                if rest.hasPrefix("<!--") {
                    guard let end = rest.range(of: "-->") else { throw LayoutError() }
                    rest = rest[end.upperBound...]
                    continue
                }
                rest = rest.dropFirst()
                // An angle bracket in a quoted style or URL never ends a tag.
                var quote: Character?
                guard
                    let end = rest.firstIndex(where: { character in
                        if let current = quote {
                            if character == current { quote = nil }
                        } else if character == "\"" || character == "'" {
                            quote = character
                        } else if character == ">" {
                            return true
                        }
                        return false
                    })
                else { throw LayoutError() }
                let tag = rest[..<end]
                rest = rest[end...].dropFirst()
                let closing = tag.first == "/"
                let name = tag.dropFirst(closing ? 1 : 0).prefix { !$0.isWhitespace && $0 != "/" }.lowercased()
                switch name {
                case "head", "style", "script", "noscript", "template", "iframe", "object", "svg", "textarea":
                    guard !closing else { continue }
                    guard let close = rest.range(of: "</\(name)>", options: .caseInsensitive) else {
                        throw LayoutError()
                    }
                    rest = rest[close.upperBound...]
                case "table", "tr", "td", "th":
                    try tableTag(name, closing: closing, tag: tag)
                case "br", "p", "div", "hr", "li", "h1", "h2", "h3", "h4", "h5", "h6":
                    append("\n")
                default: break
                }
            }
            guard stack.isEmpty else { throw LayoutError() }
            append(Self.decoded(rest))
            let lines = text.split(maxSplits: 40_000, whereSeparator: \.isNewline)
            guard lines.count <= 40_000 else { throw ImportError.size }
            let summary = lines.lazy.map(Self.cleaned).filter { !$0.isEmpty }.joined(separator: "\n")
            return MailHTML(text: summary, tables: tables)
        }

        mutating func append(_ value: String) {
            guard !stack.isEmpty else {
                text += value
                return
            }
            // Keep a label and its value on the same line when the source
            // wraps or indents individual cells. Only the row ends that line.
            for character in value { text.append(character.isNewline ? " " : character) }
            stack[stack.count - 1].cell?.append(contentsOf: value)
        }

        mutating func tableTag(_ name: String, closing: Bool, tag: Substring) throws {
            text += (name == "th" || name == "td") ? " " : "\n"
            if name == "table" && !closing {
                guard stack.count < 12 else { throw ImportError.size }
                // Mail clients often wrap the actual statement in a layout table.
                if !stack.isEmpty { stack[stack.count - 1].nested = true }
                stack.append(Table())
                return
            }
            guard let i = stack.indices.last else { throw LayoutError() }
            switch name {
            case "table":
                let table = stack.removeLast()
                guard !table.inRow else { throw LayoutError() }
                if !table.nested && !table.rows.isEmpty {
                    guard !table.merged else { throw LayoutError() }
                    guard tables.count < 64 else { throw ImportError.size }
                    tables.append(table.rows)
                }
            case "tr":
                guard closing == stack[i].inRow, stack[i].cell == nil else { throw LayoutError() }
                stack[i].inRow = !closing
                if closing {
                    guard stack[i].rows.count < 10_100 else { throw ImportError.size }
                    let row = stack[i].row
                    if !row.isEmpty { stack[i].rows.append(row) }
                    stack[i].row = []
                }
            default:
                guard stack[i].inRow else { throw LayoutError() }
                if closing {
                    guard let value = stack[i].cell else { throw LayoutError() }
                    guard stack[i].row.count < 128 else { throw ImportError.size }
                    stack[i].row.append(Self.cleaned(value[...]))
                    stack[i].cell = nil
                } else {
                    guard stack[i].cell == nil else { throw LayoutError() }
                    let attributes = tag.lowercased()
                    if attributes.contains("colspan") || attributes.contains("rowspan") { stack[i].merged = true }
                    stack[i].cell = ""
                }
            }
        }

        static func cleaned(_ value: Substring) -> String {
            var result = ""
            var space = false
            for character in value {
                if character.isWhitespace {
                    space = !result.isEmpty
                } else {
                    if space { result += " " }
                    result.append(character)
                    space = false
                }
            }
            return result
        }

        static func decoded(_ value: Substring) -> String {
            var rest = value
            var result = ""
            while let amp = rest.firstIndex(of: "&") {
                result += rest[..<amp]
                rest = rest[amp...].dropFirst()
                guard let end = rest.prefix(12).firstIndex(of: ";"),
                    let scalar = entity(rest[..<end])
                else {
                    result += "&"
                    continue
                }
                result.unicodeScalars.append(scalar)
                rest = rest[end...].dropFirst()
            }
            result += rest
            return result
        }

        static func entity(_ name: Substring) -> Unicode.Scalar? {
            switch name {
            case "amp": return "&"
            case "lt": return "<"
            case "gt": return ">"
            case "quot": return "\""
            case "apos": return "'"
            case "nbsp", "ensp", "emsp", "thinsp": return " "
            case "yen": return "¥"
            default:
                guard name.first == "#" else { return nil }
                let hex = name.hasPrefix("#x") || name.hasPrefix("#X")
                guard let number = UInt32(name.dropFirst(hex ? 2 : 1), radix: hex ? 16 : 10),
                    number >= 32, number != 127
                else { return nil }
                return Unicode.Scalar(number)
            }
        }
    }
}
