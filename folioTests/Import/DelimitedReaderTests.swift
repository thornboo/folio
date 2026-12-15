import Foundation
import Testing

@testable import folio

struct DelimitedReaderTests {
    @Test func keepsPreambleColumnOrderAndLongIdentifiers() throws {
        let text =
            "\u{feff}交易记录明细\r\n\r\n时间,商户,交易号,金额,\r\n"
            + "2026-01-01,\"咖啡,茶，点心\",00012345678901234567890\t,16.80,\r\n"
            + "合计,1 笔\r\n"
        let rows = try DelimitedReader.rows(Data(text.utf8))
        #expect(
            rows == [
                ["交易记录明细"], [""], ["时间", "商户", "交易号", "金额", ""],
                ["2026-01-01", "咖啡,茶，点心", "00012345678901234567890\t", "16.80", ""],
                ["合计", "1 笔"],
            ])
    }

    @Test func preservesQuotedNewlinesEscapedQuotesWhitespaceAndEmptyCells() throws {
        let text = "  \"小店\"\"A\"\"\r\n二楼\" ,\"000123\"\t,=\"000456\",,\r,,,"
        let rows = try DelimitedReader.rows(Data(text.utf8))
        #expect(rows == [["  小店\"A\"\r\n二楼 ", "000123\t", "=\"000456\"", "", ""], ["", "", "", ""]])
    }

    @Test func detectsTabSeparatedExportsAfterIntroductoryLines() throws {
        let text = "说明,导出时间,金额\n交易号\t金额\t商户\n123\t2.00\t\"早餐,咖啡\t外带\"\n321\t3.00\t"
        let rows = try DelimitedReader.rows(Data(text.utf8))
        #expect(rows[1] == ["交易号", "金额", "商户"])
        #expect(rows[2] == ["123", "2.00", "早餐,咖啡\t外带"])
        #expect(rows[3] == ["321", "3.00", ""])
        #expect(try DelimitedReader.rows(Data("1\t".utf8)) == [["1", ""]])
    }

    @Test func readsGBKAndFourByteGB18030Characters() throws {
        let data = Data([
            0xc0, 0xee, 0xcb, 0xc4, 0x2c, 0xbf, 0xa7, 0xb7, 0xc8, 0x0a, 0x95, 0x32, 0x82, 0x36, 0x2c, 0x33,
        ])
        #expect(try DelimitedReader.rows(data) == [["李四", "咖啡"], ["𠀀", "3"]])
    }

    @Test func readsBothUTF16ByteOrders() throws {
        for (bom, encoding) in [
            (Data([0xfe, 0xff]), String.Encoding.utf16BigEndian), (Data([0xff, 0xfe]), .utf16LittleEndian),
        ] {
            let data = try #require("账单,金额\r\n茶,3.00".data(using: encoding))
            #expect(try DelimitedReader.rows(bom + data) == [["账单", "金额"], ["茶", "3.00"]])
        }
    }

    @Test func rejectsTruncatedQuotesEncodingErrorsAndBinaryContent() {
        for data in [
            Data(), Data([0xff]), Data([0x81]), Data([0xef, 0xbb, 0xbf, 0xbf, 0xa7]),
            Data([0xfe, 0xff, 0]), Data([0xff, 0xfe, 0x00, 0xd8]), Data([0x50, 0x4b, 0x03, 0x04]),
            Data("a\u{0000}b,c".utf8), Data("a,\u{fffd}".utf8), Data("a,\"b".utf8),
            Data("a,\"b\"c,d".utf8), Data("a,b\"c,d".utf8),
        ] {
            #expect(throws: (any Error).self) { try DelimitedReader.rows(data) }
        }
    }

    @Test func rejectsWideLongOrOversizeExports() throws {
        let wide = String(repeating: ",", count: 127)
        #expect(try DelimitedReader.rows(Data(wide.utf8)).first?.count == 128)
        let lines = String(repeating: "a\n", count: 20_000)
        #expect(try DelimitedReader.rows(Data(lines.utf8)).count == 20_000)
        for data in [
            Data((wide + ",").utf8), Data((lines + "a").utf8),
            Data(String(repeating: wide + "\n", count: 7_813).utf8),
            Data(repeating: 0, count: 16 * 1024 * 1024 + 1),
        ] {
            #expect(throws: (any Error).self) { try DelimitedReader.rows(data) }
        }
    }
}
