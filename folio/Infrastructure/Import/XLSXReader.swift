import Foundation

/// Reads the first nonempty visible worksheet in workbook order. Numeric cells remain
/// text so the importer can interpret Excel dates and never round an order ID.
enum XLSXReader {
    enum Failure: LocalizedError {
        case invalid, encrypted, limit, formula, dateSystem, empty

        var errorDescription: String? {
            switch self {
            case .invalid: "无法读取这份 Excel 账单。请使用原始的 .xlsx 文件，或另存为 CSV。"
            case .encrypted: "请先解密账单，并选择未加密的 .xlsx 文件。"
            case .limit: "Excel 账单过大或结构过于复杂，请缩短导出时间范围后重试。"
            case .formula: "账单中含有公式或错误值。请核对后另存为仅含数值的 CSV。"
            case .dateSystem: "此工作簿使用 1904 年日期系统，请先将日期转换为文本再导出 CSV。"
            case .empty: "没有找到可读取的账单工作表。"
            }
        }
    }

    static func rows(_ data: Data) throws -> [[String]] {
        var first: [[String]] = []
        try visitSheets(data) { rows in
            first = rows
            return false
        }
        return first
    }

    /// Continue only while the caller needs another nonempty, visible worksheet.
    /// A personal ledger may have a cover sheet before the actual transactions.
    static func visitSheets(_ data: Data, _ visit: ([[String]]) throws -> Bool) throws {
        let zip = try XLSXArchive(data)
        let book = try SpreadsheetPart(zip.read("xl/workbook.xml"), root: "workbook")
        let links = try SpreadsheetPart(zip.read("xl/_rels/workbook.xml.rels"), root: "Relationships")
        var strings: [String] = []
        if let path = links.sharedPath {
            strings = try SpreadsheetPart(zip.read(path), root: "sst").shared
        }
        var seen: Set<String> = []
        var found = false
        for id in book.sheets {
            try Task.checkCancellation()
            guard let path = links.worksheets[id] else { continue }
            guard seen.insert(path).inserted else { throw Failure.invalid }
            let sheet = try SpreadsheetPart(zip.read(path), root: "worksheet", strings: strings)
            guard sheet.hasContent else { continue }
            found = true
            if try !visit(sheet.rows) { return }
        }
        if !found { throw Failure.empty }
    }
}

private final class SpreadsheetPart: NSObject, XMLParserDelegate {
    private typealias Failure = XLSXReader.Failure

    private(set) var sheets: [String] = []
    private(set) var worksheets: [String: String] = [:]
    private(set) var sharedPath: String?
    private(set) var shared: [String]
    private(set) var rows: [[String]] = []
    private(set) var hasContent = false

    private let root: String
    private var failure: Failure?
    private var stack: [String] = []
    private var row: [String] = []
    private var cellType = ""
    private var hasValue = false
    private var text = ""
    private var collecting = false
    private var cellCount = 0
    private var textBytes = 0

    init(_ xml: Data, root: String, strings: [String] = []) throws {
        self.root = root
        self.shared = strings
        super.init()
        // Exported worksheets are UTF-8. Disallow DTDs, including internal entity expansion.
        guard !xml.contains(0), xml.range(of: Data("<!DOCTYPE".utf8)) == nil,
            xml.range(of: Data("<!ENTITY".utf8)) == nil
        else { throw Failure.invalid }
        let parser = XMLParser(data: xml)
        parser.delegate = self
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        let ok = parser.parse()
        if let failure { throw failure }
        guard ok, parser.parserError == nil, stack.isEmpty else { throw Failure.invalid }
    }

    func parser(
        _ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
        qualifiedName: String?, attributes attrs: [String: String]
    ) {
        guard failure == nil else { return }
        guard stack.count < 48 else { return stop(parser, .limit) }
        guard !collecting else { return stop(parser, .invalid) }
        if stack.isEmpty && name != root { return stop(parser, .invalid) }
        let parent = stack.last
        stack.append(name)
        switch root {
        case "workbook":
            if name == "workbookPr", ["1", "true", "on"].contains(attrs["date1904"]?.lowercased()) {
                return stop(parser, .dateSystem)
            }
            if name == "sheet", parent == "sheets", (attrs["state"] ?? "visible") == "visible" {
                guard let id = attrs["r:id"] ?? attrs["id"] ?? attrs.first(where: { $0.key.hasSuffix(":id") })?.value
                else { return stop(parser, .invalid) }
                guard sheets.count < 512 else { return stop(parser, .limit) }
                sheets.append(id)
            }
        case "Relationships":
            guard name == "Relationship", parent == "Relationships",
                let type = attrs["Type"]?.split(separator: "/").last, type == "worksheet" || type == "sharedStrings"
            else { return }
            guard let id = attrs["Id"], let target = attrs["Target"], attrs["TargetMode"] != "External",
                !target.contains(":"), !target.contains(".."), !target.contains("\\")
            else { return stop(parser, .invalid) }
            let path = target.hasPrefix("/") ? String(target.dropFirst()) : "xl/" + target
            guard path.hasPrefix("xl/"), path.hasSuffix(".xml") else { return stop(parser, .invalid) }
            if type == "worksheet" {
                guard worksheets.count < 512 else { return stop(parser, .limit) }
                guard worksheets[id] == nil else { return stop(parser, .invalid) }
                worksheets[id] = path
            } else {
                guard sharedPath == nil else { return stop(parser, .invalid) }
                sharedPath = path
            }
        case "sst":
            if name == "si" { text = "" }
            if name == "t" && (parent == "si" || parent == "r") { collecting = true }
        case "worksheet":
            switch (parent, name) {
            case ("sheetData", "row"):
                row = []
                if let ref = attrs["r"] {
                    guard let number = Int(ref), number > rows.count else { return stop(parser, .invalid) }
                    guard number <= 25_000 else { return stop(parser, .limit) }
                    while rows.count + 1 < number { rows.append([]) }
                }
                guard rows.count < 25_000 else { return stop(parser, .limit) }
            case ("row", "c"):
                beginCell(parser, attrs)
            case ("c", "f"): stop(parser, .formula)
            case ("c", "v"), ("c", "is"):
                guard !hasValue, (name == "is") == (cellType == "inlineStr") else { return stop(parser, .invalid) }
                hasValue = true
                collecting = name == "v"
            case ("is", "t"), ("r", "t"):
                collecting = cellType == "inlineStr" && stack.contains("is")
            default: break
            }
        default: stop(parser, .invalid)
        }
    }

    private func beginCell(_ parser: XMLParser, _ attrs: [String: String]) {
        guard stack.dropLast(2).last == "sheetData" else { return stop(parser, .invalid) }
        var column = row.count + 1
        if let ref = attrs["r"] {
            let letters = ref.utf8.prefix { (65...90).contains($0) }
            guard !letters.isEmpty, letters.count <= 3,
                Int(ref.dropFirst(letters.count)) == rows.count + 1
            else { return stop(parser, .invalid) }
            column = letters.reduce(0) { $0 * 26 + Int($1) - 64 }
        }
        guard column > row.count else { return stop(parser, .invalid) }
        guard column <= 128, cellCount + column - row.count <= 400_000 else { return stop(parser, .limit) }
        cellCount += column - row.count
        while row.count + 1 < column { row.append("") }
        text = ""
        hasValue = false
        cellType = attrs["t"] ?? "n"
        if cellType == "e" { return stop(parser, .formula) }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard collecting else { return }
        guard text.utf8.count + string.utf8.count <= 16_384 else { return stop(parser, .limit) }
        text += string
    }

    func parser(_ parser: XMLParser, foundCDATA block: Data) {
        guard let string = String(data: block, encoding: .utf8) else { return stop(parser, .invalid) }
        self.parser(parser, foundCharacters: string)
    }

    func parser(
        _ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?
    ) {
        guard failure == nil, stack.popLast() == name else { return stop(parser, .invalid) }
        if name == "t" || name == "v" { collecting = false }
        if root == "sst", name == "si", stack.last == "sst" {
            guard shared.count < 250_000 else { return stop(parser, .limit) }
            shared.append(text)
        }
        guard root == "worksheet" else { return }
        if name == "c", stack.last == "row" {
            if cellType == "s", !text.isEmpty {
                guard let index = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)),
                    shared.indices.contains(index)
                else { return stop(parser, .invalid) }
                text = shared[index]
            }
            textBytes += text.utf8.count
            guard textBytes <= 24 * 1_024 * 1_024 else { return stop(parser, .limit) }
            if !hasContent && text.contains(where: { !$0.isWhitespace }) { hasContent = true }
            row.append(text)
        } else if name == "row", stack.last == "sheetData" {
            rows.append(row)
        }
    }

    private func stop(_ parser: XMLParser, _ error: Failure) {
        guard failure == nil else { return }
        failure = error
        parser.abortParsing()
    }
}
