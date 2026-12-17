import Foundation
import Testing

@testable import folio

struct SmallSpendingAnalysisTests {
    private func ticket(
        _ fen: Int64, _ merchant: String? = nil, day: String = "2025-03-01", returned: Int64 = 0,
        kind: EntryKind = .expense, reversed: Bool = false, channel: String = "支付宝", category: String? = nil
    ) -> LedgerEntry {
        let date = CreditCycle.date(day, timeZone: .gmt) ?? .distantPast
        return LedgerEntry(
            id: UUID().uuidString,
            draft: .init(
                kind: kind, amountFen: fen, accountID: "card", channel: channel, memo: merchant, category: category),
            accountName: "工资卡", destinationName: nil, occurredAt: date, businessDay: day,
            reversedAt: reversed ? date : nil, statementID: nil, linkedBill: nil, originalExpenseID: nil,
            refundedFen: returned, historical: false)
    }

    @Test func equalWindowsIncludeLeapDayAndNeverOverlap() throws {
        let entries = [
            ticket(30, day: "2024-03-02"), ticket(20, day: "2024-03-01"), ticket(20, day: "2024-02-29"),
            ticket(10, day: "2024-02-01"), ticket(30, day: "2024-01-31"), ticket(25, day: "2024-01-02"),
            ticket(15, day: "2024-01-01"),
        ]
        let analysis = try SmallSpendingAnalysis(entries: entries, today: "2024-03-01", limitFen: 30)
        #expect(analysis.current.startDay == "2024-02-01" && analysis.current.totalFen == 50)
        #expect(analysis.previous.startDay == "2024-01-02" && analysis.previousEndDay == "2024-01-31")
        #expect(analysis.previous.totalFen == 55 && analysis.deltaFen == -5)
        #expect(analysis.activeDays == 3 && analysis.averageTicketFen == 16)
        #expect(!analysis.isRising)
    }

    @Test func largestIncreaseUsesNetChangeRatherThanTheBiggestCategory() throws {
        let entries = [
            ticket(2500, day: "2025-01-30", category: "交通"),
            ticket(1100, day: "2025-01-30", returned: 500, category: "餐饮"),
            ticket(2600, category: "交通"), ticket(2000, returned: 200, category: "餐饮"),
        ]
        let comparison = try SmallSpendingAnalysis(entries: entries, today: "2025-03-01", limitFen: 3000)
        #expect(comparison.categories.first?.id == "交通")
        #expect(comparison.leadingIncrease?.id == "餐饮")
        #expect(comparison.leadingIncrease?.changeFen == 1200)
        let incomplete = try SmallSpendingAnalysis(
            entries: Array(entries.suffix(2)), today: "2025-03-01", limitFen: 3000)
        #expect(incomplete.leadingIncrease == nil)
    }

    @Test func bothWindowsFilterOriginalPricesAndUseNetExpenseAmounts() throws {
        let history = "2025-01-30"
        let rows = [
            ticket(3000, returned: 500), ticket(3001, returned: 3000), ticket(3000, returned: 3000),
            ticket(3000, reversed: true), ticket(500, kind: .transfer), ticket(500, kind: .repayment),
            ticket(500, kind: .income), ticket(500, kind: .refund),
            ticket(2100, day: history, returned: 100), ticket(3100, day: history, returned: 1100),
            ticket(700, day: history, reversed: true),
        ]
        let analysis = try SmallSpendingAnalysis(entries: rows, today: "2025-03-01", limitFen: 3000)
        #expect(analysis.current.totalFen == 2500 && analysis.previous.totalFen == 2000)
        #expect(analysis.current.entries.count == 1 && analysis.previous.entries.count == 1)
        #expect(analysis.deltaFen == 500 && analysis.averageTicketFen == 2500)
        let lower = try SmallSpendingAnalysis(entries: rows, today: "2025-03-01", limitFen: 2100)
        #expect(lower.current.totalFen == 0 && lower.previous.totalFen == 2000)
        #expect(lower.averageTicketFen == nil && lower.activeDays == 0 && lower.categories.isEmpty)
    }

    @Test func onlyNamedRepeatMerchantsQualifyAndChildrenRollUpToTheirParent() throws {
        var tea = ticket(1000, "云朵", returned: 200, category: "饮品")
        tea.classification = .init(
            postingID: "p", categoryID: "tea", operationID: nil, projectID: nil, locked: false, exists: true,
            parentName: "餐饮")
        let entries = [
            ticket(2200, nil), ticket(2000, "支付宝"), ticket(2100, "  "), ticket(2500, "单次", category: "购物"),
            tea, ticket(900, "云朵", channel: "微信支付", category: "餐饮"),
            ticket(900, "同名", returned: 400, category: "交通"), ticket(900, "同名", category: "交通"),
        ]
        let analysis = try SmallSpendingAnalysis(entries: entries, today: "2025-03-01", limitFen: 3000)
        #expect(analysis.leadingGroup?.id == "云朵" && analysis.leadingGroup?.totalFen == 1700)
        #expect(analysis.leadingGroup?.entries.count == 2 && analysis.activeDays == 1)
        #expect(analysis.categories.map(\.id) == ["未分类", "购物", "餐饮", "交通"])
        #expect(analysis.categories.map(\.count) == [3, 1, 2, 2])
        #expect(analysis.categories.map(\.totalFen) == [6300, 2500, 1700, 1400])
        #expect(analysis.current.totalFen == 11900 && analysis.previous.totalFen == 0 && !analysis.isRising)
    }

    @Test func linkedBankAndWalletEvidenceStillCountAsOnePurchase() async throws {
        try await AgentTestLedger.withLedger { store, _ in
            let bank = AgentTestLedger.lunch.replacingOccurrences(of: "WX001", with: "BANK01")
            try await AgentTestLedger.load([AgentTestLedger.lunch], into: store)
            try await AgentTestLedger.load([bank], into: store, source: .bank)
            let data = try await store.snapshot()
            let id = try #require(data.entries.first?.id)
            #expect(data.imports.linked[id]?.count == 2)
            let report = try SmallSpendingAnalysis(entries: data.entries, today: "2025-01-03", limitFen: 3000)
            #expect(report.current.entries.count == 1 && report.current.totalFen == 2850)
            #expect(report.leadingGroup == nil && report.averageTicketFen == 2850)
        }
    }

    @Test func warningsRequireThreePurchasesPriorActivityOneTicketLimitAndTwentyPercent() throws {
        func alert(_ before: [Int64], _ after: [Int64], limit: Int64 = 1000) throws -> Bool {
            let entries = after.map { ticket($0) } + before.map { ticket($0, day: "2025-01-30") }
            return try SmallSpendingAnalysis(entries: entries, today: "2025-03-01", limitFen: limit).isRising
        }
        #expect(try !alert([], [1000, 1000, 1000]))
        #expect(try !alert([100], [1000, 1000]))
        #expect(try !alert([1000], [900, 900, 199]))
        #expect(try alert([1000], [900, 900, 200]))
        let five = [Int64](repeating: 1000, count: 5)
        #expect(try alert(five, five + [1000]))
        #expect(try !alert(five + [1], five + [1000, 1]))
        #expect(try alert(five + [1], five + [1000, 2]))
        let large = Int64.max / 6
        let prior = [Int64](repeating: large, count: 5)
        #expect(try alert(prior, prior + [large], limit: large))
    }

    @Test func invalidLimitsDatesAndOverflowNeverProduceAnAlert() throws {
        #expect(throws: LedgerError.invalidAmount) {
            try SmallSpendingAnalysis(entries: [], today: "2025-03-01", limitFen: 0)
        }
        #expect(throws: LedgerError.invalidDate) {
            try SmallSpendingAnalysis(entries: [], today: "2025-02-29", limitFen: 20)
        }
        for day in ["2025-03-01", "2025-01-30"] {
            #expect(throws: SpendingPlan.Failure.amountOverflow) {
                try SmallSpendingAnalysis(
                    entries: [ticket(.max, day: day), ticket(1, day: day)], today: "2025-03-01", limitFen: .max)
            }
        }
    }
}
