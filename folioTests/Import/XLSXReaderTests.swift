import Foundation
import Testing
import zlib

@testable import folio

struct XLSXReaderTests {
    @Test func wechatWorkbookReachesTheSameDocumentParser() async throws {
        let header = ["交易时间", "交易类型", "交易对方", "商品", "收/支", "金额(元)", "支付方式", "当前状态", "交易单号"]
        let values = ["45658.375", "商户消费", "早安咖啡", "早餐", "支出", "16.80", "零钱", "支付成功", "00812345678901234567890012"]
        func row(_ cells: [String]) -> String {
            "<row>" + cells.map { "<c t=\"inlineStr\"><is><t>\($0)</t></is></c>" }.joined() + "</row>"
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".xlsx")
        defer { try? FileManager.default.removeItem(at: file) }
        try workbook(row(header) + row(values), deflated: true).write(to: file)
        let document = try await StatementReader.read(file, preferredSource: nil, alias: "")
        let line = try #require(document.lines.first)
        #expect(document.source == .wechat && line.day == "2025-01-01")
        #expect(line.amountFen == 1680 && line.category == "餐饮" && line.kind == .payment)
        #expect(line.externalID == StatementValues.externalID(values[8]))
        #expect(Calendar(identifier: .gregorian).component(.hour, from: line.date) == 9)
    }

    @Test(arguments: [false, true])
    func preservesSparsePositionsRichTextAndExactNumbers(deflated: Bool) throws {
        let sheet = """
            <row r="1"><c r="A1" t="s"><v>0</v></c><c r="C1" t="s"><v>1</v></c></row>
            <row r="3"><c r="A3"><v>46017.125</v></c>
              <c r="C3" t="inlineStr"><is><t>00000000888888889999999999000123</t></is></c>
              <c t="s"><v>2</v></c><c t="n"><v>16.80</v></c><c t="d"><v>2026-01-04T03:00:00</v></c>
            </row>
            """
        let data = try workbook(sheet, deflated: deflated)
        let rows = try XLSXReader.rows(data)
        #expect(
            rows == [
                ["交易时间", "", "交易单号"], [],
                ["46017.125", "", "00000000888888889999999999000123", "测试 & 咖啡", "16.80", "2026-01-04T03:00:00"],
            ])
    }

    @Test func ignoresHiddenAndEmptyWorksheetsInWorkbookOrder() throws {
        let data = try workbook("<row><c t=\"inlineStr\"><is><r><t>测试</t></r><r><t>商户</t></r></is></c></row>")
        #expect(try XLSXReader.rows(data) == [["测试商户"]])
        let empty = try workbook("<row><c/><c t=\"inlineStr\"><is><t>   </t></is></c></row>")
        #expect(throws: XLSXReader.Failure.empty) { try XLSXReader.rows(empty) }
    }

    @Test func rejectsUnsafeArchiveMetadataBeforeInflating() throws {
        let file = try workbook("<row><c><v>123</v></c></row>", deflated: true)
        let central = try #require(file.range(of: Data([0x50, 0x4b, 0x01, 0x02]))).lowerBound
        var oversized = file
        oversized[central + 27] = 5
        #expect(throws: XLSXReader.Failure.limit) { try XLSXReader.rows(oversized) }
        var wrongOffset = file
        wrongOffset[central + 45] = 255
        #expect(throws: XLSXReader.Failure.invalid) { try XLSXReader.rows(wrongOffset) }
        var encrypted = file
        encrypted[central + 8] |= 1
        #expect(throws: XLSXReader.Failure.encrypted) { try XLSXReader.rows(encrypted) }
        var falseSize = file
        falseSize[central + 24] ^= 1
        #expect(throws: XLSXReader.Failure.invalid) { try XLSXReader.rows(falseSize) }
    }

    @Test func rejectsMalformedArchiveEncryptionAndIncorrectChecksum() throws {
        let file = try workbook("<row><c><v>128</v></c></row>")
        let amount = try #require(file.range(of: Data("128".utf8)))
        var corrupt = file
        corrupt[amount.lowerBound] = 57
        for bad in [Data(), Data([0x50, 0x4b]), Data(file.dropLast()), corrupt] {
            #expect(throws: XLSXReader.Failure.invalid) { try XLSXReader.rows(bad) }
        }
        let encrypted = Data([0xd0, 0xcf, 0x11, 0xe0, 0xa1, 0xb1, 0x1a, 0xe1])
        #expect(throws: XLSXReader.Failure.encrypted) { try XLSXReader.rows(encrypted) }
    }

    @Test func refusesFormulasExternalEntitiesAndAmbiguousDates() throws {
        let formula = try workbook("<row><c><f>1+1</f><v>2</v></c></row>")
        #expect(throws: XLSXReader.Failure.formula) { try XLSXReader.rows(formula) }
        let dtd = try workbook(
            "<row><c><v>&external;</v></c></row>",
            prefix: """
                <!DOCTYPE worksheet [<!ENTITY external SYSTEM "file:///example">]>
                """)
        #expect(throws: XLSXReader.Failure.invalid) { try XLSXReader.rows(dtd) }
        let otherCalendar = try workbook("<row><c><v>46017</v></c></row>", calendar: "1")
        #expect(throws: XLSXReader.Failure.dateSystem) { try XLSXReader.rows(otherCalendar) }
    }

    @Test(arguments: [
        "<row><c t=\"s\"><v>-1</v></c></row>",
        "<row><c t=\"s\"><v>9</v></c></row>",
        "<row><c r=\"A1\"/><c r=\"A1\"/></row>",
        "<row><c r=\"B2\"/></row>",
        "<row><c><v>1</v><v>2</v></c></row>",
        "<row><c t=\"inlineStr\"><v>100</v></c></row>",
        "<row><c r=\"XFD1\"/></row>",
        "<row r=\"999999\"/>",
        "<row><c><v>3</v></row>",
    ])
    func rejectsInvalidCellsAndOversizedRanges(_ sheet: String) throws {
        let file = try workbook(sheet)
        #expect(throws: XLSXReader.Failure.self) { try XLSXReader.rows(file) }
    }

    /// Make a tiny workbook in memory. Its physical sheet order differs from its visible order.
    private func workbook(
        _ content: String, deflated: Bool = false, prefix: String = "", calendar: String = "0"
    ) throws -> Data {
        let rel = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
        let parts = [
            (
                "xl/workbook.xml",
                """
                <workbook xmlns:r="\(rel)"><workbookPr date1904="\(calendar)"/><sheets>
                  <sheet r:id="a" state="hidden"/><sheet r:id="b"/><sheet r:id="c"/>
                </sheets></workbook>
                """
            ),
            (
                "xl/_rels/workbook.xml.rels",
                """
                <Relationships>
                  <Relationship Id="c" Type="\(rel)/worksheet" Target="/xl/worksheets/sheet2.xml"/>
                  <Relationship Id="b" Type="\(rel)/worksheet" Target="worksheets/sheet3.xml"/>
                  <Relationship Id="a" Type="\(rel)/worksheet" Target="worksheets/sheet1.xml"/>
                  <Relationship Id="d" Type="\(rel)/sharedStrings" Target="sharedStrings.xml"/>
                </Relationships>
                """
            ),
            (
                "xl/sharedStrings.xml",
                """
                <sst><si><t>交易时间</t></si><si><t>交易单号</t></si>
                <si><r><t>测试</t></r><r><t> &amp; 咖啡</t></r><rPh><t>pinyin</t></rPh></si></sst>
                """
            ),
            ("xl/worksheets/sheet1.xml", "<worksheet><sheetData><row><c><v>42</v></c></row></sheetData></worksheet>"),
            ("xl/worksheets/sheet2.xml", "\(prefix)<worksheet><sheetData>\(content)</sheetData></worksheet>"),
            ("xl/worksheets/sheet3.xml", "<worksheet><sheetData/></worksheet>"),
        ]

        func word(_ value: Int) -> [UInt8] {
            [UInt8(truncatingIfNeeded: value), UInt8(truncatingIfNeeded: value >> 8)]
        }
        func long(_ value: Int) -> [UInt8] { word(value) + word(value >> 16) }
        var body: [UInt8] = []
        var directory: [UInt8] = []
        for (path, xml) in parts {
            let name = Array(path.utf8)
            let bytes = Array(xml.utf8)
            var payload = bytes
            if deflated {
                var length = compressBound(uLong(bytes.count))
                var compressed = [UInt8](repeating: 0, count: Int(length))
                let result = compress2(&compressed, &length, bytes, uLong(bytes.count), Z_BEST_SPEED)
                try #require(result == Z_OK)
                // Strip zlib's two-byte header and four-byte checksum for ZIP raw DEFLATE.
                payload = Array(compressed[2..<Int(length) - 4])
            }
            let checksum = crc32(0, bytes, uInt(bytes.count))
            let method = deflated ? 8 : 0
            let flags = deflated ? 8 : 0
            let fields = word(20) + word(flags) + word(method) + long(0)
            let sizes = long(Int(checksum)) + long(payload.count) + long(bytes.count)
            let lengths = word(name.count) + word(0)
            directory += long(0x0201_4b50) + word(20) + fields + sizes + lengths
            directory += [UInt8](repeating: 0, count: 10) + long(body.count) + name
            // Exercise streaming archives with a trailing descriptor and stored files with local sizes.
            body += long(0x0403_4b50) + fields + (deflated ? [UInt8](repeating: 0, count: 12) : sizes)
            body += lengths + name + payload
            if deflated { body += long(0x0807_4b50) + sizes }
        }
        let end = long(0x0605_4b50) + long(0) + word(parts.count) + word(parts.count)
        let offsets = long(directory.count) + long(body.count) + word(0)
        return Data(body + directory + end + offsets)
    }
}
