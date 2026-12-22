import Foundation
import Testing

@testable import folio

struct LegacyReaderTests {
    @Test func iCostKeepsOriginalDimensionsWithoutCountingRefundsOrFeesAsIncome() throws {
        let csv = """
            日期,类型,金额,一级分类,二级分类,账户1,账户2,备注,货币,标签,账本,退款,优惠,手续费,账单ID
            2025-01-02 12:00:03,支出,"-1,200.68",餐饮,聚餐,工资卡,,"面馆,晚餐",CNY,#聚餐#出游,家庭,0,0,0,COST001
            2025/01/03,转账,300,,,工资卡,零钱,,人民币,,,0,,,
            2025-01-04,收入,80,退款,,工资卡,,,CNY,,,,,,
            2025-01-04,支出,40,购物,,工资卡,,,USD,,,,,,
            2025-01-04,支出,40,购物,,工资卡,,,CNY,,,12,,,
            2025-01-04,转账,50,,,工资卡,零钱,,CNY,,,,,1,
            """
        let result = try LegacyReader.decode(Data(csv.utf8), format: "csv", provider: .iCost)
        #expect(result.rows.count == 2 && result.skipped.map(\.row) == [4, 5, 6, 7])
        let purchase = try #require(result.rows.first)
        #expect(purchase.kind == .expense && purchase.amountFen == 120068 && !purchase.dateOnly)
        #expect(purchase.category == "餐饮" && purchase.subcategory == "聚餐")
        #expect(purchase.account == "工资卡" && purchase.memo == "面馆,晚餐" && purchase.book == "家庭")
        #expect(purchase.tags == ["聚餐", "出游"] && purchase.externalID?.count == 64)
        let transfer = try #require(result.rows.last)
        #expect(transfer.kind == .transfer && transfer.account == "工资卡" && transfer.destination == "零钱")
        #expect(transfer.dateOnly && transfer.day == "2025-01-03")
    }

    @Test func sharkTextExportsWorkWithAndWithoutAnAccount() throws {
        let tsv = """
            鲨鱼记账明细
            日期\t收支类型\t类别\t金额\t备注
            2025年1月2日\t支出\t餐饮/咖啡\t16.80\t早餐
            2025年1月3日\t收入\t工资\t+5000\t
            2025年1月4日\t收入\t工资\t-5000\t冲突
            2025年1月5日\t支出\t其他\t8.85\t待报销
            """
        let text = try #require(tsv.data(using: .utf16LittleEndian))
        let result = try LegacyReader.decode(text, format: "xls", provider: .shark)
        let bigEndian = try #require(tsv.data(using: .utf16BigEndian))
        #expect(try LegacyReader.decode(bigEndian, format: "tsv", provider: .shark).rows == result.rows)
        #expect(result.rows.map(\.amountFen) == [1680, 500000] && result.skipped.map(\.row) == [5, 6])
        let first = try #require(result.rows.first)
        #expect(first.day == "2025-01-02" && first.dateOnly && first.account == nil && first.externalID == nil)
        #expect(first.category == "餐饮" && first.subcategory == "咖啡")
        let csv = """
            日期,收支类型,类别,账户,金额,备注,不计入收支
            2025-01-05,支出,水果,零钱,12.88,苹果,否
            2025-01-06,支出,水果,零钱,12.88,礼物,是
            """
        let detail = try LegacyReader.decode(Data(csv.utf8), format: "csv", provider: .shark)
        #expect(detail.rows.count == 1 && detail.rows.first?.account == "零钱" && detail.skipped.first?.row == 3)
        #expect(throws: LegacyReader.Failure.provider) {
            try LegacyReader.decode(text, format: "tsv", provider: .iCost)
        }
        #expect(throws: LegacyReader.Failure.ambiguous) {
            try LegacyReader.decode(Data("日期,收支,金额,金额\n2025-01-05,支出,10,20".utf8), format: "csv", provider: .shark)
        }
    }

    @Test func iCostWorkbookAcceptsExcelDatesAndNamedCategories() throws {
        func row(_ cells: [String]) -> String {
            "<row>" + cells.map { "<c t=\"inlineStr\"><is><t>\($0)</t></is></c>" }.joined() + "</row>"
        }
        let header = row(["日期", "类型", "金额", "父分类", "子分类", "账户", "备注", "币种代码", "标签"])
        let line = row(["45658.375", "支出", "9.25", "出行", "公交", "工资卡", "通勤", "CNY", "上班，日常"])
        let file = try XLSXReaderTests().workbook(header + line, deflated: true)
        let result = try LegacyReader.decode(file, format: "xlsx", provider: .iCost)
        let item = try #require(result.rows.first)
        #expect(item.kind == .expense && item.amountFen == 925 && item.day == "2025-01-01" && !item.dateOnly)
        #expect(item.category == "出行" && item.subcategory == "公交" && item.tags == ["上班", "日常"])
    }
}
