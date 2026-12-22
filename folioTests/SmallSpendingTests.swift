import Foundation
import Testing

@testable import folio

struct SmallSpendingTests {
    private func entry(
        _ name: String?, _ fen: Int64, day: String = "2025-03-01", kind: EntryKind = .expense,
        returned: Int64 = 0, reversed: Bool = false, channel: String = "支付宝", category: String? = nil
    ) -> LedgerEntry {
        let date = CreditCycle.date(day) ?? .distantPast
        return LedgerEntry(
            id: UUID().uuidString,
            draft: .init(
                kind: kind, amountFen: fen, accountID: "bank", channel: channel, memo: name, category: category),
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

    @Test func longerWindowsKeepNetTicketsAndDistinctActiveDaysInEachGroup() throws {
        let entries = [
            entry("咖啡", 1100, day: "2025-03-31", returned: 100, category: "餐饮"),
            entry("茶", 500, day: "2025-03-31", category: "餐饮"),
            entry("咖啡", 1500, day: "2025-01-31", category: "餐饮"),
            entry("地铁", 1000, day: "2025-01-01"), entry("过早", 200, day: "2024-12-31"),
        ]
        let sixty = try SmallSpending(entries: entries, today: "2025-03-31", limitFen: 3000, days: 60)
        let ninety = try SmallSpending(entries: entries, today: "2025-03-31", limitFen: 3000, days: 90)
        #expect(sixty.startDay == "2025-01-31" && sixty.totalFen == 3000)
        #expect(ninety.startDay == "2025-01-01" && ninety.totalFen == 4000)
        #expect(ninety.groups.first?.entries.map(\.id) == [entries[0].id, entries[2].id])
        let groups = ninety.categoryGroups
        #expect(groups.map(\.id) == ["餐饮", "未分类"])
        let dining = try #require(groups.first)
        #expect(dining.activeDays == 2 && dining.averageTicketFen == 1000)
        #expect(dining.share(of: ninety.totalFen) == 0.75)
    }

    @Test func splitTicketsCountOncePerParentAndUsePersonalAmounts() throws {
        func part(_ name: String, _ amount: Int64, parent: String? = nil, advance: Bool = false) -> ExpensePart {
            ExpensePart(
                id: name, kind: advance ? .advance : .personal, name: name, amountFen: amount,
                category: advance ? nil : .init(id: name, path: name), parentID: parent, parentName: parent,
                project: nil, dueOn: nil, closedBy: nil, recoveries: [])
        }
        var ticket = entry("门店一", 3000, returned: 200)
        ticket.canonicalMerchant = "茶铺"
        ticket.expenseParts = try ExpensePart.allocate(
            [
                part("茶", 1000, parent: "餐饮"), part("点心", 600, parent: "餐饮"), part("交通", 300),
                part("同事", 1100, advance: true),
            ], original: ticket)
        var advance = entry("茶铺", 800)
        advance.expenseParts = [part("同事", 800, advance: true)]
        let entries = [ticket, advance, entry("茶铺", 700, category: "餐饮")]
        let analysis = try SmallSpendingAnalysis(entries: entries, today: "2025-03-02", limitFen: 3000)
        #expect(analysis.current.totalFen == 2400 && analysis.current.entries.count == 2)
        #expect(analysis.leadingGroup?.id == "茶铺" && analysis.leadingGroup?.totalFen == 2400)
        #expect(analysis.categories.map(\.totalFen) == [2100, 300] && analysis.categories.first?.count == 2)
        let dining = try #require(analysis.current.categoryGroups.first)
        #expect(dining.id == "餐饮" && dining.amountFen(for: ticket) == 1400)
        #expect(!SmallSpending.includes(ticket, limitFen: 2999))
        let pace = try SpendingPace(entries: entries, today: "2025-03-02", limitFen: 3000)
        #expect(pace.topCategory == "餐饮" && pace.categoryFen == 2100 && pace.merchantFen == 2400)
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
