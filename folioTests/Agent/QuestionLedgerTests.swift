import Foundation
import Testing

@testable import folio

struct QuestionLedgerTests {
    private let january = QuestionPeriod(start: "2025-01-01", end: "2025-01-31", label: "1 月")
    private let february = QuestionPeriod(start: "2025-02-01", end: "2025-02-28", label: "2 月")

    private func ticket(
        _ id: String, _ amount: Int64, _ kind: EntryKind = .expense, day: String = "2025-02-01",
        refunded: Int64 = 0, reversed: Bool = false, history: Bool = false, category: String? = nil,
        memo: String? = nil, channel: String? = nil, account: String = "bank", destination: String? = nil,
        original: String? = nil
    ) -> LedgerEntry {
        let date = CreditCycle.date(day, timeZone: .gmt) ?? .distantPast
        var entry = LedgerEntry(
            id: id,
            draft: .init(
                kind: kind, amountFen: amount, accountID: account, destinationID: destination,
                channel: channel, memo: memo, category: category),
            accountName: account, destinationName: destination, occurredAt: date, businessDay: day,
            reversedAt: reversed ? date : nil, statementID: nil, linkedBill: nil, originalExpenseID: original,
            refundedFen: refunded, historical: history)
        if let category, let separator = category.range(of: " / ") {
            entry.classification = .init(
                postingID: id, categoryID: category, operationID: nil, projectID: nil,
                locked: false, exists: true, parentName: String(category[..<separator.lowerBound]))
        }
        return entry
    }

    private func snapshot(_ entries: [LedgerEntry], linked: [String: [ImportEvidence]] = [:]) throws -> LedgerSnapshot {
        let window = try #require(PlanningWindow(today: february.end, cadence: .rolling))
        let accounts = ["bank", "savings"].map {
            LedgerAccount(id: $0, name: $0, kind: .bank, balanceFen: 0, heldFen: 0, openingDay: "2025-02-01")
        }
        let card = CreditAccount(
            id: "card", name: "信用卡", kind: .creditCard, openingDay: "2025-01-01", limitFen: nil,
            statementDay: 1, paymentDay: 12, payFromID: "bank", outstandingFen: 0, unbilledFen: 0,
            unbilled: [], statements: [])
        let book = try SavingsBook(
            goals: [], today: window.today, entries: entries, accounts: accounts, hasPending: false)
        return LedgerSnapshot(
            accounts: accounts, creditAccounts: [card], entries: entries, cashFen: 0, todayExpenseFen: 0,
            imports: .init(pending: [], batches: [], linked: linked), wishes: [], savings: book,
            plan: CashPlan(window: window, settings: .init(), cashFen: 0))
    }

    @Test func matchedPaymentCanIdentifyManualEntryWithoutGuessingMaskedOrAmbiguousNames() throws {
        let manual = ticket("manual", 450, memo: "出差早餐", channel: "银行")
        func link(
            _ merchant: String, _ source: StatementSource, identified: Bool = true, undone: Bool = false
        ) -> ImportEvidence {
            let line = StatementLine(
                id: merchant, row: 1, kind: .payment, direction: .outgoing, amountFen: manual.amountFen,
                date: manual.occurredAt, dateOnly: false, merchant: merchant, method: "工资卡",
                category: nil, externalID: nil, reason: nil, identifiedMerchant: identified)
            return ImportEvidence(
                batchID: "batch", source: source, scope: "scope", line: line, accountID: "bank", reason: nil,
                conflictsWith: nil, acceptedVersionFen: nil, linkID: merchant, transactionID: manual.id,
                createdEntry: false, hasActiveEntry: false, state: "accepted", undone: undone)
        }
        let accepted = [link("平台扣款", .bank), link("Morning Brew", .alipay)]
        let data = try snapshot([manual], linked: [manual.id: accepted])
        #expect(QuestionLedger.merchant(for: manual, in: data) == "Morning Brew")
        #expect(QuestionLedger.paymentChannel(manual, in: data) == "支付宝")
        let found = try answer(.expenses, data, filter: .init(channel: "支付宝", keyword: "BREW"))
        #expect(found.amountFen == 450 && found.evidence.first?.entryIDs == [manual.id])
        let discarded = [
            link("门店***", .alipay), link("交易摘要", .bank, identified: false),
            link("微信支付", .wechat), link("已撤销来源", .wechat, undone: true),
        ]
        for links in [discarded, accepted + [link("另一家门店", .wechat)]] {
            let uncertain = try snapshot([manual], linked: [manual.id: links])
            #expect(QuestionLedger.merchant(for: manual, in: uncertain) == nil)
            #expect(try answer(.merchants, uncertain).amountFen == nil)
        }
    }

    private func answer(
        _ intent: QuestionIntent, _ data: LedgerSnapshot, filter: QuestionFilter = .init(),
        period: QuestionPeriod? = nil, compare: Bool = false, limit: Int64 = 3000, measure: QuestionMeasure = .total
    ) throws -> QuestionAnswer {
        let query = LedgerQuestion(
            intent: intent, period: period ?? february, comparison: compare ? january : nil,
            filter: filter, measure: measure)
        return try QuestionLedger.answer(query, in: data, limitFen: limit)
    }

    @Test func averagesCompareEachPeriodsOwnDaysOrEffectiveTicketsAndKeepNetEvidence() throws {
        let data = try snapshot([
            ticket("a", 200, refunded: 5), ticket("b", 100), ticket("full", 100, refunded: 100),
            ticket("void", 80, reversed: true), ticket("large", 3001, refunded: 3000),
            ticket("prior", 310, day: january.end),
        ])
        let daily = try answer(.small, data, compare: true, measure: .daily)
        #expect(daily.amountFen == 11 && daily.title.contains("日均"))
        #expect(daily.summary.contains("28 天") && daily.rows.first?.label.contains("31 天") == true)
        #expect(daily.rows.prefix(3).map(\.value) == [Yuan.format(10), "+" + Yuan.format(1), Yuan.format(295)])
        #expect(daily.rows.dropFirst(2).allSatisfy { $0.label.contains("合计") })
        let ticketAverage = try answer(.small, data, compare: true, measure: .perEntry)
        #expect(ticketAverage.amountFen == 148 && ticketAverage.title.contains("笔均"))
        #expect(ticketAverage.rows.first?.value == Yuan.format(310))
        #expect(ticketAverage.rows.dropFirst().first?.value == Yuan.format(-162))
        for result in [daily, ticketAverage] {
            #expect(result.rows.count <= 5 && result.note?.contains("四舍五入") == true)
            #expect(result.evidence.map(\.entryIDs) == [["a", "b"], ["prior"]])
        }
    }

    @Test func averagesDistinguishEmptyWindowsRoundSafelyAndRejectOtherMeasures() throws {
        let empty = try snapshot([])
        let flows: [QuestionIntent] = [.expenses, .small, .income, .transfers, .repayments, .refunds]
        for intent in flows {
            #expect(try answer(intent, empty, measure: .daily).amountFen == 0)
            #expect(try answer(intent, empty, measure: .perEntry).amountFen == nil)
        }
        let data = try snapshot([ticket("income", .max, .income)])
        let days = QuestionPeriod(start: "2025-02-01", end: "2025-02-02", label: "两天")
        let daily = try answer(.income, data, period: days, measure: .daily)
        #expect(daily.amountFen == Int64.max / 2 + 1)
        #expect(try answer(.income, data, measure: .perEntry).amountFen == Int64.max)
        for intent in [QuestionIntent.summary, .merchants, .largest] {
            #expect(throws: QuestionClarification.self) { try answer(intent, data, measure: .daily) }
        }
        #expect(throws: QuestionClarification.self) { try answer(.expenses, data, measure: .gap) }
    }

    @Test func linkedStatementsAndCrossMonthRefundUseOneJournalAndSeparateDates() async throws {
        try await AgentTestLedger.withLedger { store, _ in
            let bank = AgentTestLedger.lunch.replacingOccurrences(of: "WX001", with: "BANK01")
            let refund = AgentTestLedger.refund.replacingOccurrences(of: "2025-01-02", with: "2025-02-02")
            try await AgentTestLedger.load([AgentTestLedger.lunch], into: store)
            try await AgentTestLedger.load([bank], into: store, source: .bank)
            try await AgentTestLedger.load([refund], into: store)
            let pending = try await store.snapshot()
            let original = try #require(pending.entries.first)
            #expect(pending.imports.linked[original.id]?.count == 2)
            #expect(try answer(.refunds, pending).amountFen == 0)
            let event = try #require(pending.imports.pending.first)
            try await store.resolveImport(event, as: .refund(expense: original.id))
            let posted = try await store.snapshot()
            let returned = try #require(posted.entries.first { $0.kind == .refund })
            let merchants = try answer(.merchants, posted, filter: .init(channel: "微信"), period: january)
            #expect(merchants.amountFen == 2000)
            #expect(merchants.rows.first?.label.contains("云朵面馆") == true)
            #expect(merchants.evidence.first?.entryIDs == [original.id])
            let channels = try answer(.expenses, posted, filter: .init(byChannel: []), period: january)
            #expect(channels.amountFen == 2000)
            #expect(channels.rows.count == 1 && channels.rows.first?.label.contains("微信支付") == true)
            #expect(channels.evidence.first?.entryIDs == [original.id])
            #expect(try answer(.expenses, posted, filter: .init(channel: "银行"), period: january).amountFen == 0)
            #expect(try answer(.summary, posted).amountFen == 0)
            #expect(try answer(.refunds, posted).evidence.first?.entryIDs == [returned.id])
            #expect(try answer(.refunds, posted).amountFen == 850)
            _ = try await store.reverse(transactionID: returned.id)
            let reversed = try await store.snapshot()
            #expect(try answer(.expenses, reversed, period: january).amountFen == 2850)
            #expect(try answer(.refunds, reversed).amountFen == 0)
        }
    }

    @Test func summaryIncludesHistoryButExcludesReversedRefundedAndInternalFlows() throws {
        let data = try snapshot([
            ticket("future", 1000, day: "2025-03-01"), ticket("older", 1000, day: "2025-01-31"),
            ticket("income", 700, .income, day: february.end), ticket("void", 1, .income, reversed: true),
            ticket("history", 1100, refunded: 100, history: true, category: "餐饮 / 午餐"),
            ticket("full", 3000, refunded: 3000), ticket("voided", 5000, reversed: true),
            ticket("return", 100, .refund, original: "history"), ticket("ignored", 300, .refund, reversed: true),
            ticket("transfer", 8000, .transfer, destination: "savings"),
            ticket("payment", 3030, .repayment, destination: "card"),
        ])
        let report = try answer(.summary, data)
        #expect(report.amountFen == -300)
        #expect(report.rows.map(\.value) == [Yuan.format(700), Yuan.format(1000)])
        #expect(report.evidence.first?.entryIDs == ["income", "history"])
        #expect(try answer(.income, data).amountFen == 700)
        #expect(try answer(.refunds, data, filter: .init(category: "餐饮")).amountFen == 100)
        #expect(try answer(.transfers, data, filter: .init(accountID: "savings")).amountFen == 8000)
        #expect(try answer(.transfers, data, filter: .init(accountKind: .bank)).amountFen == 8000)
        #expect(try answer(.repayments, data, filter: .init(accountKind: .creditCard)).amountFen == 3030)
        #expect(try answer(.repayments, data, filter: .init(accountID: "bank")).amountFen == 3030)
    }

    @Test func bothPeriodsApplyAllFiltersToNetAmountsAndOnlySmallChecksOriginalPrice() throws {
        let data = try snapshot([
            ticket("current", 3000, refunded: 1000, category: "餐饮 / 饮品", memo: "A Café", channel: "微信"),
            ticket("above", 3001, refunded: 1001, category: "餐饮", memo: "a café", channel: "微信支付"),
            ticket("other", 2000, category: "购物 / 饮品", memo: "A Café", channel: "微信支付"),
            ticket("low", 2500, refunded: 1000, category: "餐饮", memo: "A Café", channel: "微信支付"),
            ticket("high", 2001, category: "餐饮", memo: "A Café", channel: "微信支付"),
            ticket("prior", 2000, day: january.start, history: true, category: "餐饮", memo: "a café", channel: "微信"),
            ticket("bank", 2000, day: january.end, category: "餐饮", memo: "A Café", channel: "银行"),
            ticket("missing", 2000, day: january.end, category: "餐饮", memo: "烘焙", channel: "微信支付"),
            ticket("anonymous", 2000, memo: "a café", channel: "微信支付"),
        ])
        let filter = QuestionFilter(
            accountID: "bank", category: "餐饮", channel: "微信支付", keyword: "ACAFÉ", minFen: 2000, maxFen: 2000)
        let expenses = try answer(.expenses, data, filter: filter, compare: true)
        #expect(expenses.amountFen == 4000)
        #expect(expenses.evidence.map(\.entryIDs) == [["current", "above"], ["prior"]])
        #expect(expenses.rows.first?.value == Yuan.format(2000))
        #expect(expenses.rows.dropFirst().first?.value == "+" + Yuan.format(2000))
        for term in ["bank", "餐饮", "微信支付", "ACAFÉ", "≥", "≤", february.start, february.end] {
            #expect(expenses.summary.contains(term))
        }
        let small = try answer(.small, data, filter: filter, compare: true)
        #expect(small.amountFen == 2000 && small.evidence.map(\.entryIDs) == [["current"], ["prior"]])
        #expect(try answer(.expenses, data, filter: .init(category: "餐饮 / 饮品")).amountFen == 2000)
        #expect(try answer(.expenses, data, filter: .init(category: "未分类")).amountFen == 2000)
    }

    @Test func rankingKeepsAllEvidenceAndLargestReportsNetTiesWithoutTreatingMemosAsMerchants() throws {
        let rows = (1...7).map { ticket("id\($0)", Int64($0), category: "分类\($0)", memo: "备注\($0)") }
        let data = try snapshot(rows + [ticket("tie", 100, refunded: 93, category: "分类6")])
        let report = try answer(.expenses, data)
        #expect(report.amountFen == 35 && report.rows.count == 5)
        #expect(report.rows.first?.value == Yuan.format(13))
        #expect(report.evidence.first?.entryIDs == rows.map(\.id) + ["tie"])
        let largest = try answer(.largest, data)
        #expect(largest.amountFen == 7 && largest.evidence.first?.entryIDs == ["id7", "tie"])
        #expect(QuestionLedger.merchant(for: rows[0], in: data) == nil)
        let merchants = try answer(.merchants, data)
        #expect(merchants.evidence.isEmpty && merchants.rows.isEmpty && merchants.summary.contains("8 笔商户不明"))
        let absent = try answer(.largest, data, filter: .init(keyword: "找不到"))
        #expect(absent.amountFen == nil && absent.evidence.isEmpty)
    }

    @Test func splitAnswersCountEachTicketOnceAndKeepOnlyThePersonalCategoryShare() throws {
        var entry = ticket("split", 2100, refunded: 150, category: "居住", memo: "原始备注")
        entry.canonicalMerchant = "云朵小铺"
        entry.splitID = "split"
        func part(_ id: String, _ amount: Int64, _ name: String?) -> ExpensePart {
            let parent = name == "餐饮 / 饮品" ? "餐饮" : nil
            return .init(
                id: id, kind: name == nil ? .advance : .personal, name: id, amountFen: amount,
                category: name.map { LedgerCategory(id: $0, path: $0) }, parentID: parent, parentName: parent,
                project: nil, dueOn: nil, closedBy: nil, recoveries: [])
        }
        entry.expenseParts = try ExpensePart.allocate(
            [part("a", 500, "餐饮 / 饮品"), part("b", 250, "餐饮 / 饮品"), part("c", 300, "交通"), part("d", 1050, nil)],
            original: entry)
        var receipt = ticket("recovery", 500, .income)
        receipt.recoveryID = "recovery"
        let data = try snapshot([entry, receipt, ticket("pay", 700, .income)])
        let query = try QuestionParser.parse("本月饮品支出", in: data)
        let result = try QuestionLedger.answer(query, in: data, limitFen: 3000)
        let evidence = try #require(result.evidence.first)
        #expect(result.amountFen == 600 && result.rows.first?.label == "餐饮 / 饮品 · 1 笔")
        #expect(evidence.entryIDs == ["split"] && evidence.category == "餐饮 / 饮品")
        #expect(QuestionLedger.amount(for: entry, intent: evidence.intent, category: evidence.category) == 600)
        #expect(try answer(.small, data, filter: .init(category: "餐饮"), measure: .perEntry).amountFen == 600)
        #expect(try answer(.expenses, data, filter: .init(category: "居住")).amountFen == 0)
        let merchants = try answer(.merchants, data)
        #expect(merchants.amountFen == 900 && merchants.rows.first?.label == "云朵小铺 · 1 笔")
        #expect(try answer(.income, data).evidence.first?.entryIDs == ["pay"])
        #expect(try answer(.summary, data).amountFen == -200)
    }

    @Test func invalidQueriesAndBothKindsOfOverflowFailClosed() throws {
        let data = try snapshot([ticket("one", .max), ticket("two", 1)])
        let invalid: [LedgerQuestion] = [
            .init(intent: .unclear, period: january), .init(intent: .balance, period: january),
            .init(intent: .income), .init(intent: .expenses, period: february, comparison: february),
            .init(intent: .expenses, period: .init(start: "2025-02-29", end: "2025-03-01", label: "")),
            .init(intent: .income, period: february, filter: .init(accountID: "unknown")),
            .init(intent: .small, period: february, filter: .init(minFen: 200, maxFen: 199)),
            .init(intent: .repayments, period: february, filter: .init(category: "未分类")),
        ]
        for query in invalid {
            #expect(throws: QuestionClarification.self) {
                try QuestionLedger.answer(query, in: data, limitFen: 3000)
            }
        }
        #expect(throws: QuestionClarification.self) { try answer(.small, data, limit: 0) }
        #expect(throws: QuestionClarification.self) { try answer(.expenses, data) }
        #expect(try answer(.largest, data).amountFen == Int64.max)
        let opposite = try snapshot([ticket("salary", .max, .income), ticket("debit", 1, day: january.end)])
        #expect(throws: QuestionClarification.self) { try answer(.summary, opposite, compare: true) }
    }
}
