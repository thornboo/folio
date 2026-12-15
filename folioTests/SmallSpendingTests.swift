import Foundation
import Testing

@testable import folio

struct SmallSpendingTests {
    private func entry(
        _ name: String?, _ fen: Int64, day: String = "2025-03-01", kind: EntryKind = .expense,
        returned: Int64 = 0, reversed: Bool = false, channel: String = "支付宝"
    ) -> LedgerEntry {
        let date = CreditCycle.date(day) ?? .distantPast
        return LedgerEntry(
            id: UUID().uuidString,
            draft: .init(kind: kind, amountFen: fen, accountID: "bank", channel: channel, memo: name),
            accountName: "工资卡", destinationName: nil, occurredAt: date, businessDay: day,
            reversedAt: reversed ? date : nil, statementID: nil, linkedBill: nil, originalExpenseID: nil,
            refundedFen: returned, historical: false)
    }

    @Test func inclusiveWindowFiltersReversalsAndLargePurchasesBeforeOffsettingReturns() throws {
        let entries = [
            entry("咖啡", 1680, returned: 680),
            entry("退货", 1800, returned: 1800),
            entry("超限", 3001, returned: 3000),
            entry("撤销", 10, reversed: true),
            entry("临界", 3000, day: "2025-01-31"),
            entry("太早", 1000, day: "2025-01-30"),
            entry("未来", 1000, day: "2025-03-02"),
            entry("转账", 100, kind: .transfer), entry("还款", 200, kind: .repayment),
            entry("退款", 680, kind: .refund), entry("工资", 100, kind: .income),
        ]
        let month = try SmallSpending(entries: entries, today: "2025-03-01", limitFen: 3000)
        #expect(month.startDay == "2025-01-31" && month.totalFen == 4000 && month.entries.count == 2)
        #expect(month.groups.map(\.id) == ["临界", "咖啡"])
        let today = try SmallSpending(entries: entries, today: "2025-03-01", limitFen: 3000, todayOnly: true)
        #expect(today.totalFen == 1000 && today.entries.count == 1)
        let reduced = try SmallSpending(entries: entries, today: "2025-03-01", limitFen: 1300)
        #expect(reduced.entries.isEmpty && reduced.totalFen == 0)
    }

    @Test func mixedChannelsGroupByNameAndKeepEqualTotalsStable() throws {
        let entries = [
            entry("咖啡", 800), entry("交通", 1600), entry("咖啡", 800, channel: "微信支付"),
            entry(nil, 200), entry("支付宝", 100),
        ]
        let result = try SmallSpending(entries: entries, today: "2025-03-01", limitFen: 3000)
        #expect(result.groups.map(\.id) == ["咖啡", "交通", ""])
        #expect(result.groups.map(\.totalFen) == [1600, 1600, 300])
        #expect(result.groups.first?.entries.count == 2 && result.totalFen == 3500)
    }

    @Test func invalidThresholdAndOverflowDoNotProduceAFalseTotal() throws {
        #expect(throws: LedgerError.invalidAmount) {
            try SmallSpending(entries: [], today: "2025-03-01", limitFen: 0)
        }
        #expect(throws: SpendingPlan.Failure.amountOverflow) {
            try SmallSpending(entries: [entry("A", .max), entry("B", 1)], today: "2025-03-01", limitFen: .max)
        }
    }
}
