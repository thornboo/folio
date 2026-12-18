import Foundation
import Testing

@testable import folio

struct QuestionPlanTests {
    private func snapshot(_ accounts: [LedgerAccount], cash: Int64?, issue: PlanningError? = nil) throws
        -> LedgerSnapshot
    {
        let window = try #require(PlanningWindow(today: "2025-01-01", cadence: .rolling))
        return LedgerSnapshot(
            accounts: accounts, creditAccounts: [], entries: [], cashFen: cash, todayExpenseFen: 0,
            imports: .init(pending: [], batches: [], linked: [:]), wishes: [],
            savings: try SavingsBook(
                goals: [], today: window.today, entries: [], accounts: accounts, hasPending: false),
            plan: CashPlan(window: window, settings: .init(), cashFen: cash, accounts: accounts, issue: issue))
    }

    private func account(_ id: String, _ balance: Int64, held: Int64 = 0, kind: AccountKind = .bank) -> LedgerAccount {
        LedgerAccount(id: id, name: id, kind: kind, balanceFen: balance, heldFen: held, openingDay: "2025-01-01")
    }

    @Test func balancesKeepNegativeAmountsAndCountEachHoldOnce() throws {
        let data = try snapshot(
            [account("工资卡", 2300, held: 500), account("卡二", -400), account("零钱", 3000, kind: .wallet)],
            cash: 4400)
        let all = try QuestionPlan.answer(.init(intent: .balance), in: data)
        let banks = try QuestionPlan.answer(.init(intent: .balance, filter: .init(accountKind: .bank)), in: data)
        let wage = try QuestionPlan.answer(.init(intent: .balance, filter: .init(accountID: "工资卡")), in: data)
        #expect(all.amountFen == 4400 && banks.amountFen == 1400 && wage.amountFen == 1800)
        #expect(wage.rows.contains { $0.label == "冻结金额" && $0.value == Yuan.format(500) })
    }

    @Test func questionsNeverSilentlyDropAnUnsupportedScopeOrInventABalance() throws {
        let data = try snapshot([account("卡", 100)], cash: 100)
        let period = QuestionPeriod(start: "2025-01-01", end: "2025-01-01", label: "今天")
        let invalid: [LedgerQuestion] = [
            .init(intent: .expenses), .init(intent: .balance, period: period),
            .init(intent: .due, comparison: period), .init(intent: .balance, filter: .init(accountID: "未知")),
            .init(intent: .balance, filter: .init(accountID: "卡", accountKind: .bank)),
            .init(intent: .balance, filter: .init(accountKind: .creditCard)),
            .init(intent: .debt, filter: .init(accountID: "卡")), .init(intent: .debt, filter: .init(minFen: 5)),
            .init(intent: .pending, filter: .init(channel: "微信")), .init(intent: .due, filter: .init(accountID: "卡")),
            .init(intent: .available, filter: .init(category: "餐饮")), .init(intent: .available, wishID: "a"),
            .init(intent: .wishes, wishID: "未知"), .init(intent: .savings, savingsID: "未知"),
            .init(intent: .savings, wishID: "a"), .init(intent: .balance, savingsID: "a"),
            .init(intent: .balance, measure: .daily), .init(intent: .available, measure: .todayDue),
            .init(intent: .due, measure: .dueThisWindow), .init(intent: .due, measure: .perEntry),
            .init(intent: .pending, measure: .gap), .init(intent: .wishes, measure: .monthlySaved),
            .init(intent: .savings, measure: .remaining), .init(intent: .wishes, measure: .remaining),
        ]
        for query in invalid {
            #expect(throws: QuestionClarification.self) { _ = try QuestionPlan.answer(query, in: data) }
        }
        let empty = try snapshot([], cash: nil, issue: .missingSchedule)
        for intent in [QuestionIntent.available, .balance, .due] {
            #expect(throws: QuestionClarification.self) {
                _ = try QuestionPlan.answer(.init(intent: intent), in: empty)
            }
        }
        let overflow = try snapshot([account("卡", .max), account("另一张", 1)], cash: nil)
        #expect(throws: QuestionClarification.self) {
            _ = try QuestionPlan.answer(.init(intent: .balance, filter: .init(accountKind: .bank)), in: overflow)
        }
    }

    @Test func dailyRoomAndFirstGapUseTheSamePlanAsOverdueAndUpcomingBills() async throws {
        try await AgentTestLedger.withLedger { store, _ in
            let day = try #require(CreditCycle.date("2025-01-01"))
            try await store.savePlanning(.init(cadence: .monthly(26), emergencyFen: 100_000, dailyFloorFen: 10_000))
            try await store.addBill(name: "水电", amountFen: 20_000, dueOn: "2024-12-31")
            try await store.addBill(name: "房租", amountFen: 150_000, dueOn: "2025-01-03")
            try await store.addBill(name: "车位", amountFen: 30_000, dueOn: "2025-01-03")
            try await store.addBill(name: "发薪日", amountFen: 100_000, dueOn: "2025-01-26")
            let data = try await store.snapshot(on: day)
            let available = try QuestionPlan.answer(.init(intent: .available), in: data)
            #expect(available.amountFen == 200_000 && available.destination == .forecast)
            #expect(available.rows.contains { $0.label == "日均可用" && $0.value == Yuan.format(8000) })
            #expect(
                available.rows.contains { $0.label.contains("2025-01-21") && $0.value.contains(Yuan.format(50_000)) })
            let due = try QuestionPlan.answer(.init(intent: .due), in: data)
            #expect(due.amountFen == 200_000 && due.destination == .plan)
            #expect(due.rows.contains { $0.label.contains("2024-12-31") && $0.value == Yuan.format(20_000) })
            #expect(due.rows.contains { $0.label.contains("2025-01-03") && $0.value == Yuan.format(180_000) })
            #expect(try QuestionPlan.answer(.init(intent: .due, measure: .overdue), in: data).amountFen == 20_000)
            #expect(try QuestionPlan.answer(.init(intent: .due, measure: .todayDue), in: data).amountFen == 0)
            let month = try await AgentCoordinator.answer("本月待付多少？", in: data)
            #expect(month.query.measure == .dueThisMonth && month.answer.amountFen == 280_000)
            #expect(month.answer.rows.count == 3)
            let next = try QuestionPlan.answer(.init(intent: .due, measure: .nextDue), in: data)
            #expect(next.amountFen == 180_000 && next.summary.contains("2025-01-03"))
            let daily = try QuestionPlan.answer(.init(intent: .available, measure: .daily), in: data)
            #expect(daily.amountFen == 8000 && daily.title.contains("日均"))
            let gap = try QuestionPlan.answer(.init(intent: .available, measure: .gap), in: data)
            #expect(gap.amountFen == 50_000 && gap.rows.first?.value == Yuan.format(0))
            try await store.addBill(name: "维修", amountFen: 400_000, dueOn: "2025-01-04")
            let revised = try await store.snapshot(on: day)
            let cycle = try await AgentCoordinator.answer("下次发工资前要付多少钱", in: revised, suggested: .due)
            #expect(cycle.query.measure == .total && cycle.answer.amountFen == 600_000)
            let short = try QuestionPlan.answer(.init(intent: .available, measure: .gap), in: revised)
            #expect(short.amountFen == 450_000 && short.rows.first?.value == Yuan.format(100_000))
        }
    }

    @Test func nextPaymentCanFallBeyondPaydayAndDifferFromAllOutstandingDebt() async throws {
        try await AgentTestLedger.withLedger { store, _ in
            let start = try #require(CreditCycle.date("2025-01-01"))
            let change = try #require(CreditCycle.date("2025-01-11"))
            let bank = try #require(try await store.snapshot().accounts.first?.id)
            let payLater = try await store.addCreditAccount(
                name: "花呗", kind: .payLater, statementDay: 10, paymentDay: 20,
                openingDebtFen: 60_000, date: start)
            try await store.addCreditAccount(
                name: "信用卡", kind: .creditCard, statementDay: 10, paymentDay: 20,
                openingDebtFen: 25_000, date: start)
            try await store.savePlanning(.init(cadence: .monthly(15)))
            let bill = try await store.closeStatement(
                accountID: payLater, closesOn: #require(CreditCycle.date("2025-01-10")),
                dueOn: #require(CreditCycle.date("2025-01-20")))
            try await store.repay(statementID: bill, from: bank, amountFen: 10_000, date: change)
            try await store.record(.init(kind: .expense, amountFen: 20_000, accountID: payLater), date: change)
            let data = try await store.snapshot(on: change)
            let selected = try QuestionPlan.answer(.init(intent: .debt, filter: .init(accountID: payLater)), in: data)
            #expect(selected.amountFen == 70_000 && selected.destination == .credit(payLater))
            #expect(selected.rows.contains { $0.label.contains("2025-01-20") && $0.value == Yuan.format(50_000) })
            let type = try QuestionPlan.answer(.init(intent: .debt, filter: .init(accountKind: .creditCard)), in: data)
            #expect(type.amountFen == 25_000)
            let all = try QuestionPlan.answer(.init(intent: .debt), in: data)
            let due = try QuestionPlan.answer(.init(intent: .due), in: data)
            #expect(all.amountFen == 95_000 && due.amountFen == 0)
            for answer in [all, due] {
                let next = try #require(answer.rows.first { $0.label.contains("2025-01-20") })
                #expect(next.value.contains(Yuan.format(75_000)) && next.value.contains("预计"))
            }
            let filter = QuestionFilter(accountID: payLater)
            let expected: [(QuestionMeasure, Int64)] = [
                (.billed, 50_000), (.unbilled, 20_000), (.nextDue, 50_000), (.dueThisWindow, 0), (.todayDue, 0),
            ]
            for (measure, amount) in expected {
                let query = LedgerQuestion(intent: .debt, filter: filter, measure: measure)
                #expect(try QuestionPlan.answer(query, in: data).amountFen == amount)
            }
            try await store.addBill(name: "水费", amountFen: 5500, dueOn: "2025-01-20")
            let today = try await store.snapshot(on: #require(CreditCycle.date("2025-01-20")))
            for measure in [QuestionMeasure.todayDue, .nextDue] {
                let exact = try QuestionPlan.answer(.init(intent: .debt, measure: measure), in: today)
                #expect(exact.amountFen == 75_000 && exact.summary.contains("估算"))
                #expect(try QuestionPlan.answer(.init(intent: .due, measure: measure), in: today).amountFen == 80_500)
            }
            let late = try await store.snapshot(on: #require(CreditCycle.date("2025-01-21")))
            let next = try QuestionPlan.answer(.init(intent: .debt, filter: filter, measure: .nextDue), in: late)
            #expect(next.amountFen == 20_000 && next.summary.contains("2025-02-20"))
            for measure in [QuestionMeasure.overdue, .dueThisWindow] {
                let query = LedgerQuestion(intent: .debt, filter: filter, measure: measure)
                #expect(try QuestionPlan.answer(query, in: late).amountFen == 50_000)
            }
            let noNext = LedgerQuestion(intent: .debt, filter: .init(accountKind: .creditCard), measure: .nextDue)
            #expect(try QuestionPlan.answer(noNext, in: late).amountFen == nil)
        }
    }

    @Test func missingScheduleNeverAnswersARepaymentQuestionWithZero() async throws {
        try await AgentTestLedger.withLedger { store, _ in
            try await store.addCreditAccount(
                name: "信用卡", kind: .creditCard, statementDay: 8, paymentDay: 12, openingDebtFen: 7000)
            let data = try await store.snapshot()
            let partial = LedgerSnapshot(
                accounts: data.accounts, creditAccounts: data.creditAccounts, entries: data.entries,
                cashFen: data.cashFen, todayExpenseFen: 0, imports: data.imports, wishes: [], savings: data.savings,
                plan: CashPlan(window: data.plan.window, settings: .init(), cashFen: data.cashFen))
            #expect(try QuestionPlan.answer(.init(intent: .debt), in: partial).amountFen == 7000)
            for measure in [QuestionMeasure.todayDue, .nextDue, .overdue, .dueThisWindow, .monthlySaved] {
                #expect(throws: QuestionClarification.self) {
                    _ = try QuestionPlan.answer(.init(intent: .debt, measure: measure), in: partial)
                }
            }
        }
    }

    @Test func monthlySavingCanBeNegativeWhileTheGoalStillHasMoney() async throws {
        try await AgentTestLedger.withLedger { store, _ in
            let wage = try #require(try await store.snapshot().accounts.first?.id)
            let id = try await store.addSavingsGoal(.init(name: "旅行", targetFen: 120_000))
            let goal = try #require(try await store.snapshot().savings.goals.first)
            let january = try #require(CreditCycle.date("2025-01-31"))
            try await store.applySavings(.reserve(accountID: wage, amountFen: 50_000), to: goal, date: january)
            let updated = try #require(try await store.snapshot().savings.goals.first)
            let february = try #require(CreditCycle.date("2025-02-02"))
            try await store.applySavings(
                .withdraw(accountID: wage, amountFen: 10_000, transferID: nil), to: updated, date: february)
            let noTarget = try await store.addSavingsGoal(.init(name: "长期储蓄"))
            let data = try await store.snapshot(on: february)
            for scope in [id, nil] {
                let monthly = LedgerQuestion(intent: .savings, savingsID: scope, measure: .monthlySaved)
                #expect(try QuestionPlan.answer(monthly, in: data).amountFen == -10_000)
            }
            let remaining = LedgerQuestion(intent: .savings, savingsID: id, measure: .remaining)
            #expect(try QuestionPlan.answer(remaining, in: data).amountFen == 80_000)
            #expect(throws: QuestionClarification.self) {
                _ = try QuestionPlan.answer(.init(intent: .savings, savingsID: noTarget, measure: .remaining), in: data)
            }
        }
    }

    @Test func aRealTransferOfAlreadySavedMoneyNeitherInflatesSavingsNorReducesRoomTwice() async throws {
        try await AgentTestLedger.withLedger { store, _ in
            let wage = try #require(try await store.snapshot().accounts.first?.id)
            let bank = try await store.addAccount(name: "储蓄卡", kind: .bank, openingFen: 0)
            let id = try await store.addSavingsGoal(.init(name: "旅行", targetFen: 80_000))
            let goal = try #require(try await store.snapshot().savings.goals.first)
            try await store.applySavings(.reserve(accountID: wage, amountFen: 50_000), to: goal)
            let transfer = try await store.record(
                .init(kind: .transfer, amountFen: 50_000, accountID: wage, destinationID: bank))
            let saved = try #require(try await store.snapshot().savings.goals.first)
            try await store.applySavings(.transfer(entryID: transfer, amountFen: 50_000, movedFen: 50_000), to: saved)
            let data = try await store.snapshot()
            let result = try QuestionPlan.answer(.init(intent: .savings, savingsID: id), in: data)
            #expect(result.amountFen == 50_000 && result.destination == .savingsGoal(id))
            #expect(result.rows.contains { $0.label == "距目标还差" && $0.value == Yuan.format(30_000) })
            #expect(try QuestionPlan.answer(.init(intent: .savings), in: data).amountFen == 50_000)
            #expect(try QuestionPlan.answer(.init(intent: .available), in: data).amountFen == 450_000)
            #expect(try QuestionPlan.answer(.init(intent: .balance), in: data).amountFen == 500_000)
        }
    }

    @Test func fullySavedWishCanCreateACashGapWithoutChangingTheBudgetOrPurchasing() async throws {
        try await AgentTestLedger.withLedger { store, _ in
            let start = try #require(CreditCycle.date("2025-01-01"))
            let id = try await store.addWish(.init(name: "相机", targetFen: 400_000))
            let wish = try #require(try await store.snapshot().wishes.first)
            try await store.adjustWish(wish, by: 400_000)
            try await store.addBill(name: "房租", amountFen: 150_000, dueOn: "2025-01-02")
            let data = try await store.snapshot(on: start)
            let list = try QuestionPlan.answer(.init(intent: .wishes), in: data)
            #expect(list.amountFen == 400_000 && list.destination == .wishlist)
            let query = LedgerQuestion(intent: .wishes, wishID: id)
            let result = try QuestionPlan.answer(query, in: data)
            #expect(result.amountFen == 400_000 && result.destination == .wishImpact(id))
            #expect(result.rows.contains { $0.label == "新增现金缺口" && $0.value == Yuan.format(50_000) })
            #expect(!result.rows.contains { $0.label == "新增预算缺口" })
            let remaining = LedgerQuestion(intent: .wishes, wishID: id, measure: .remaining)
            #expect(try QuestionPlan.answer(remaining, in: data).amountFen == 0)
            let purchase = try await AgentCoordinator.answer("如果现在买相机，还能花多少？", in: data)
            #expect(purchase.answer.insight?.contains("2025-01-02") == true)
            #expect(purchase.answer.rows.contains { $0.label == "新增现金缺口" && $0.value == Yuan.format(50_000) })
            let days = try await AgentCoordinator.answer("还有几天发工资？", in: data)
            #expect(days.answer.title.contains("尚无下次发薪日") && days.answer.amountFen == nil)
            let after = try await store.snapshot(on: start)
            #expect(after.entries.isEmpty && after.wishes == data.wishes && after.cashFen == 500_000)
            try await store.setWish(#require(after.wishes.first), status: .cancelled)
            let saved = try await store.snapshot(on: start)
            let closed = try QuestionPlan.answer(query, in: saved)
            #expect(closed.amountFen == nil && closed.destination == .wish(id))
            #expect(throws: QuestionClarification.self) {
                _ = try QuestionPlan.answer(purchase.query, in: saved)
            }
        }
    }

    @Test func pendingShowsRecordsToVerifyWithoutSummingPossibleDuplicates() async throws {
        try await AgentTestLedger.withLedger { store, _ in
            try await AgentTestLedger.load([AgentTestLedger.lunch, AgentTestLedger.refund], into: store)
            let data = try await store.snapshot()
            let answer = try QuestionPlan.answer(.init(intent: .pending), in: data)
            #expect(data.imports.pending.count == 1 && answer.summary.contains("1 笔"))
            #expect(answer.destination == .imports && answer.amountFen == nil)
            #expect(answer.rows.first?.label == ImportReason.refund.title)
            #expect(try await store.snapshot().imports.pending.count == 1)
        }
    }
}
