import Foundation
import Testing

@testable import folio

struct SpendingPaceTests {
    private func entry(
        _ day: String, _ fen: Int64 = 100, name: String? = nil, category: String? = nil,
        kind: EntryKind = .expense, returned: Int64 = 0, historical: Bool = false,
        reversed: Bool = false, bill: Bool = false, wish: Bool = false
    ) -> LedgerEntry {
        let date = CreditCycle.date(day, timeZone: .gmt) ?? .distantPast
        return LedgerEntry(
            id: UUID().uuidString,
            draft: .init(
                kind: kind, amountFen: fen, accountID: "card", channel: "卡支付", memo: name, category: category),
            accountName: "工资卡", destinationName: nil, occurredAt: date, businessDay: day,
            reversedAt: reversed ? date : nil, statementID: nil,
            linkedBill: bill ? .init(id: "rent", name: "房租", dueOn: day) : nil,
            originalExpenseID: nil, refundedFen: returned, historical: historical,
            linkedWish: wish ? .init(id: "gift", name: "礼物") : nil)
    }

    @Test func thirtyCompleteDaysIncludeLeapDayAndExcludeToday() throws {
        let rows = [
            entry("2024-01-30", .max), entry("2024-01-31"), entry("2024-02-01"), entry("2024-02-29"),
            entry("2024-02-30", .max), entry("2024-03-01", .max), entry("2024-03-02", .max),
        ]
        let pace = try SpendingPace(entries: rows, today: "2024-03-01", limitFen: 3000)
        #expect(pace.startDay == "2024-01-31" && pace.days == 30)
        #expect(pace.expenseCount == 3 && pace.activeDays == 3)
        #expect(pace.totalFen == 300 && pace.dailyFen == 10)
        #expect(pace.topCategory == "未分类" && pace.categoryFen == 300)
    }

    @Test func noQualifyingExpensesHaveNoCoverageOrLeaders() throws {
        let day = "2025-01-01"
        let excluded = [
            entry(day, historical: true), entry(day, reversed: true), entry(day, returned: 100),
            entry(day, bill: true), entry(day, wish: true), entry(day, kind: .income),
            entry(day, kind: .refund), entry(day, kind: .repayment), entry(day, kind: .transfer),
        ]
        let today = "2025-01-08"
        let pace = try SpendingPace(entries: excluded, today: today, limitFen: 100)
        #expect(pace.startDay == today && pace.days == 0 && pace.activeDays == 0)
        #expect(pace.totalFen == 0 && pace.expenseCount == 0 && pace.dailyFen == nil)
        #expect(pace.topCategory == nil && pace.categoryFen == 0)
        #expect(pace.frequentMerchant == nil && pace.merchantCount == 0 && pace.merchantFen == 0)
        let short = try SpendingPace(entries: excluded + [entry("2025-01-07")], today: today, limitFen: 100)
        #expect(short.startDay == "2025-01-07" && short.days == 1 && short.expenseCount == 1)
    }

    @Test func averageRequiresSevenCalendarDaysAndThreeDistinctPurchaseDays() throws {
        let rows = [entry("2025-01-01"), entry("2025-01-03"), entry("2025-01-03"), entry("2025-01-05")]
        let sparse = try SpendingPace(entries: Array(rows.prefix(3)), today: "2025-01-08", limitFen: 100)
        #expect(sparse.days == 7 && sparse.activeDays == 2 && sparse.dailyFen == nil)
        let short = try SpendingPace(entries: rows, today: "2025-01-07", limitFen: 100)
        #expect(short.days == 6 && short.activeDays == 3 && short.dailyFen == nil)
        let pace = try SpendingPace(entries: rows, today: "2025-01-08", limitFen: 100)
        #expect(pace.days == 7 && pace.activeDays == 3 && pace.expenseCount == 4)
        #expect(pace.totalFen == 400 && pace.dailyFen == 58)
    }

    @Test func netExpensesRollUpToParentsButOnlyOriginalSmallTicketsCountForMerchants() throws {
        let day = "2025-01-01"
        var tea = entry(day, 3000, name: " 茶铺 ", category: "饮品", returned: 1000)
        tea.classification = .init(
            postingID: "p", categoryID: "tea", operationID: nil, projectID: nil, locked: false, exists: true,
            parentName: "餐饮")
        let rows = [
            tea, entry(day, 1000, kind: .refund), entry(day, 700, name: "茶铺", category: "餐饮"),
            entry(day, 3001, name: "茶铺", category: "交通", returned: 2000),
            entry(day, 1500, name: "巴士", category: "交通"),
        ]
        let pace = try SpendingPace(entries: rows, today: "2025-01-08", limitFen: 3000)
        #expect(pace.expenseCount == 4 && pace.totalFen == 5201)
        #expect(pace.topCategory == "餐饮" && pace.categoryFen == 2700)
        #expect(pace.frequentMerchant == "茶铺" && pace.merchantCount == 2 && pace.merchantFen == 2700)
        let lower = try SpendingPace(entries: rows, today: "2025-01-08", limitFen: 2999)
        #expect(lower.frequentMerchant == nil && lower.totalFen == pace.totalFen)
    }

    @Test func rankingsPreferFrequencyThenNetAmountThenNameRegardlessOfInputOrder() throws {
        let day = "2025-01-01"
        let rows = [
            entry(day, 600, name: "D", category: "B"), entry(day, 600, name: "D", category: "A"),
            entry(day, 50, name: "C", category: "A"), entry(day, 50, name: "C", category: "B"),
            entry(day, 50, name: "C", category: "A"), entry(day, 100, name: "B", category: "B"),
            entry(day, 100, name: "B", category: "A"), entry(day, 100, name: "B", category: "B"),
            entry(day, 100, name: "A", category: "A"), entry(day, 100, name: "A", category: "B"),
            entry(day, 100, name: "A", category: "A"), entry(day, 50, name: "E", category: "B"),
        ]
        let pace = try SpendingPace(entries: rows, today: "2025-01-08", limitFen: 600)
        let reverse = try SpendingPace(entries: Array(rows.reversed()), today: "2025-01-08", limitFen: 600)
        #expect(pace == reverse)
        #expect(pace.frequentMerchant == "A" && pace.merchantCount == 3 && pace.merchantFen == 300)
        #expect(pace.topCategory == "A" && pace.categoryFen == 1000)
    }

    @Test func paymentChannelsAndPlaceholdersAreNeverNamedAsMerchants() throws {
        let names = [" ", " 卡支付 ", "微信", "支付宝", "银行", "未识别商户", "某***店"]
        let rows = (names + names).map { entry("2025-01-01", name: $0) }
        let pace = try SpendingPace(entries: rows, today: "2025-01-08", limitFen: 100)
        #expect(pace.expenseCount == rows.count && pace.frequentMerchant == nil)
    }

    @Test func invalidAmountsDatesAndOverflowCannotProduceAnEstimate() throws {
        let today = "2025-01-09"
        #expect(throws: LedgerError.invalidDate) {
            try SpendingPace(entries: [], today: "2025-02-29", limitFen: 100)
        }
        #expect(throws: LedgerError.invalidAmount) {
            try SpendingPace(entries: [], today: today, limitFen: 0)
        }
        for refund in [Int64.min, 101] {
            #expect(throws: LedgerError.invalidAmount) {
                try SpendingPace(entries: [entry("2025-01-01", returned: refund)], today: today, limitFen: 100)
            }
        }
        let rows = [entry("2025-01-01", .max - 2), entry("2025-01-02", 1), entry("2025-01-03", 1)]
        let pace = try SpendingPace(entries: rows, today: today, limitFen: .max)
        #expect(pace.totalFen == .max && pace.dailyFen == Int64.max / 8 + 1)
        #expect(throws: SpendingPlan.Failure.amountOverflow) {
            try SpendingPace(entries: rows + [entry("2025-01-04", 1)], today: today, limitFen: .max)
        }
    }
}
