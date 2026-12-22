import Foundation
import GRDB
import Testing

@testable import folio

@MainActor
extension RulesFixture {
    fileprivate var habits: HabitSession { ledger.habits }

    fileprivate func choose(
        _ numbers: [Int], _ category: String = "出差", merchant: String = "云朵小铺",
        account: String = "工资卡", alias: String = "", provider: StatementSource = .wechat
    ) async throws {
        let rows = numbers.map { number in
            bill(
                "HABIT-\(number)", "\(number).20", at: "2025-01-03 11:00:\(number)", account: account,
                merchant: merchant)
        }
        let settings = ImportOptions(
            categories: Dictionary(uniqueKeysWithValues: rows.indices.map { ($0 + 2, category) }))
        let current = try await preview(rows, source: provider, alias: alias, options: settings)
        try #require(current.newCount == numbers.count)
        try await ledger.commitImport(current)
    }

    fileprivate func learn() async throws {
        await habits.refresh(in: ledger)
        if !habits.enabled { try await habits.change(.learning(true), in: ledger) }
        try #require(habits.enabled && !habits.unavailable)
    }

    fileprivate func proposed(_ hint: RuleSuggestion) async throws -> RulePreview {
        let book = try await ledger.ruleBook()
        let draft = RuleDraft(source: hint.source, category: hint.category, singleFen: 2000, monthlyFen: 4000, days: 30)
        return try book.preview(draft, suggestion: hint)
    }

    fileprivate func edit(_ entry: LedgerEntry, to name: String) async throws {
        var draft = entry.draft
        draft.category = name
        try await ledger.save {
            _ = try await $0.updateEntry(id: entry.id, to: draft, date: entry.occurredAt)
        }
    }

    fileprivate func categorize(_ rows: [LedgerEntry], picked: Bool, in category: String = "tea") async throws {
        let decisions = AgentDecisionSession()
        try await decisions.load(from: ledger)
        try await decisions.prepare(
            rows.map { .classify(transaction: $0.id, category: category, picked: picked) }, in: ledger)
        try await decisions.confirm(#require(decisions.preview?.id), in: ledger)
    }
}

@MainActor
struct RuleSuggestionTests {
    @Test func threeHumanChoicesOnlyMakeADraftAndFutureImportsUseTheRealGrant() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        try await f.choose([10, 11])
        await f.habits.refresh(in: f.ledger)
        #expect(f.habits.ready && !f.habits.enabled && f.habits.suggestions.isEmpty)
        try await f.learn()
        #expect(f.habits.suggestions.isEmpty)
        try await f.choose([12])
        let cash = try f.data.cashFen
        await f.habits.refresh(in: f.ledger)
        let hint = try #require(f.habits.suggestions.first)
        #expect(hint.source.merchant == "云朵小铺" && hint.category.id == "trip" && hint.count == 3)
        #expect(hint.examples.map(\.amountFen) == [1220, 1120, 1020])
        let plan = try await f.proposed(hint)
        #expect(plan.samples.count == 4 && plan.hits == 1)
        #expect(try await f.ledger.ruleBook().versions.isEmpty)
        #expect(try await f.ledger.actionBook().history.isEmpty)
        #expect(try f.data.cashFen == cash)

        try await f.ledger.enableRule(plan)
        await f.habits.refresh(in: f.ledger)
        #expect(f.habits.suggestions.isEmpty)
        #expect(try f.data.cashFen == cash)
        #expect(try f.data.entries.filter { $0.category == "出差" }.count == 3)
        try f.setTime("2025-01-09 12:00:00")
        let future = try await f.preview([f.bill("NEXT-30", "15.00")])
        #expect(future.automaticCount == 1)
        try await f.ledger.commitImport(future)
        let receipt = try #require(try await f.ledger.actionBook().history.first)
        #expect(receipt.rule != nil && receipt.categoryID == "trip")
        let after = try f.data.cashFen
        #expect(after == cash.map { $0 - 1500 })
        try await f.undo(receipt)
        #expect(try f.data.cashFen == after)
        let book = try await f.ledger.ruleBook()
        let version = try #require(book.versions.first)
        #expect(version.usedFen == 1500)
        try await f.ledger.pauseRule(version, in: book)
        await f.habits.refresh(in: f.ledger)
        #expect(f.habits.suggestions.isEmpty)
        #expect(try BackupValidation.inspect(f.file) == LedgerStore.migrations.count)
    }

    @Test func alipayPayLaterRulesStaySeparateFromBankPurchasesAndLearningPermission() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        let bank = try #require(try f.data.accounts.first { $0.name == "工资卡" })
        try await f.ledger.save { store in
            let start = try #require(CreditCycle.date("2025-01-01"))
            _ = try await store.addCreditAccount(
                name: "花呗", kind: .payLater, statementDay: 1, paymentDay: 10, payFromID: bank.id, date: start)
        }
        try await f.choose([10, 11, 12], account: "花呗", provider: .alipay)
        try await f.learn()
        let hint = try #require(f.habits.suggestions.first)
        #expect(hint.source.accountName == "花呗" && hint.source.provider == .alipay)
        try await f.ledger.enableRule(f.proposed(hint))
        try f.setTime("2025-01-09 11:00:00")
        await f.habits.refresh(in: f.ledger)
        try await f.habits.change(.learning(false), in: f.ledger)
        #expect(!f.habits.enabled)
        let rows = [f.bill("PAY-001", "16.80", account: "花呗"), f.bill("PAY-002", "8.30")]
        let next = try await f.preview(rows, source: .alipay)
        #expect(next.automaticCount == 1 && next.ruleNotices[2]?.applies == true && next.ruleNotices[3] == nil)
        try await f.ledger.commitImport(next)
        let posted = try f.data
        #expect(posted.creditDebtFen == 5040 && posted.cashFen == 497_920)
        let receipt = try #require(try await f.ledger.actionBook().history.first)
        #expect(receipt.amountFen == 1680 && receipt.categoryID == "trip")
        try await f.undo(receipt)
        let undone = try f.data
        #expect(undone.creditDebtFen == posted.creditDebtFen && undone.cashFen == posted.cashFen)
        #expect(try BackupValidation.inspect(f.file) == LedgerStore.migrations.count)
    }

    @Test func sameMerchantOnDifferentAccountsPlatformsAndProfilesDoesNotPoolEvidence() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        try await f.choose([10, 11])
        try await f.choose([12, 13], account: "备用卡")
        try await f.choose([14, 15], alias: "工作")
        try await f.choose([16, 17], provider: .alipay)
        try await f.choose([18, 19], merchant: "云朵小铺分店")
        try await f.learn()
        #expect(f.habits.suggestions.isEmpty)
        try await f.choose([20], account: "备用卡")
        try await f.choose([21, 22], alias: "工作")
        await f.habits.refresh(in: f.ledger)
        let hints = f.habits.suggestions
        #expect(hints.map(\.count) == [4, 3])
        #expect(hints.map(\.source.accountName) == ["工资卡", "备用卡"])
        #expect(hints.first?.source.scope == StatementValues.digest(["工作"]))
        #expect(hints.last?.source.scope == StatementValues.digest([""]))
        #expect(hints.allSatisfy { $0.source.merchant == "云朵小铺" && $0.source.provider == .wechat })
    }

    @Test func inferredLabelsRepeatedImportsAndBlankChoicesAreNotHumanChoices() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        try await f.choose([10, 11], merchant: "青山咖啡")
        let row = f.bill("REPEAT-1", "3.80", at: "2025-01-04 16:30:00", merchant: "青山咖啡")
        try await f.post([row])
        #expect(try f.data.entries.first?.category == "出差")
        let duplicate = try await f.preview([row], options: .init(categories: [2: "出差"]))
        #expect(duplicate.duplicates == 1)
        try await f.choose([12], "", merchant: "青山咖啡")
        try await f.choose([13, 14, 15], merchant: "青＊咖啡")
        try await f.learn()
        #expect(f.habits.suggestions.isEmpty)
        try await f.choose([16], merchant: "青山咖啡")
        await f.habits.refresh(in: f.ledger)
        #expect(f.habits.suggestions.map(\.count) == [3])
        #expect(f.habits.suggestions.first?.source.merchant == "青山咖啡")
    }

    @Test func aRealCorrectionChangesTheVoteAndAConflictingChoiceSuppressesIt() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        try await f.choose([10, 11])
        let row = try #require(try f.data.entries.first { $0.amountFen == 1250 })
        try await f.edit(row, to: "出差")
        try await f.learn()
        let hint = try #require(f.habits.suggestions.first)
        let old = try await f.proposed(hint)
        try await f.edit(row, to: "餐饮")
        await f.habits.refresh(in: f.ledger)
        #expect(f.habits.suggestions.isEmpty)
        await #expect(throws: AgentFailure.stale) { try await f.ledger.enableRule(old) }
        try await f.choose([12, 13, 14])
        await f.habits.refresh(in: f.ledger)
        #expect(f.habits.suggestions.isEmpty)
        try await f.edit(row, to: "出差")
        await f.habits.refresh(in: f.ledger)
        #expect(f.habits.suggestions.map(\.count) == [6])
    }

    @Test func onlyRowPickerChoicesCountAndUndoWithdrawsTheirEvidence() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        let rows = (10...14).map {
            f.bill("PICK-\($0)", "\($0).70", at: "2025-01-03 11:05:\($0)")
        }
        try await f.post(rows)
        let all = try f.data.entries
        try #require(all.count == 6)
        try await f.categorize(Array(all.prefix(3)), picked: false, in: "other")
        try await f.learn()
        #expect(f.habits.suggestions.isEmpty)
        try await f.categorize(Array(all.suffix(3)), picked: true)
        await f.habits.refresh(in: f.ledger)
        let hint = try #require(f.habits.suggestions.first)
        #expect(hint.count == 3 && hint.category.path == "餐饮 / 饮品")
        let plan = try await f.proposed(hint)
        #expect(plan.hits == 0)
        let receipt = try #require(try await f.ledger.actionBook().history.first { $0.categoryID == "tea" })
        try await f.undo(receipt)
        await f.habits.refresh(in: f.ledger)
        #expect(f.habits.suggestions.isEmpty)
        await #expect(throws: AgentFailure.stale) { try await f.ledger.enableRule(plan) }
        #expect(try BackupValidation.inspect(f.file) == LedgerStore.migrations.count)
    }

    @Test func refundedAndWithdrawnPurchasesCannotAnchorARule() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        try await f.choose([10, 11, 12])
        try await f.learn()
        #expect(f.habits.suggestions.first?.count == 3)
        try await f.post(["2025-01-04 15:00:00,云朵小铺,收入,1.20,工资卡,退款成功,HABIT-REFUND"])
        let event = try #require(try f.data.imports.pending.first)
        let purchase = try #require(try f.data.entries.first { $0.amountFen == 1020 })
        try await f.ledger.save { try await $0.resolveImport(event, as: .refund(expense: purchase.id)) }
        await f.habits.refresh(in: f.ledger)
        #expect(f.habits.suggestions.isEmpty)
        try await f.choose([13])
        let batch = try #require(try f.data.imports.batches.first?.id)
        await f.habits.refresh(in: f.ledger)
        #expect(f.habits.suggestions.first?.count == 3)
        try await f.ledger.save { try await $0.undoImport(batch) }
        await f.habits.refresh(in: f.ledger)
        #expect(f.habits.suggestions.isEmpty)
    }

    @Test func dismissingOneSourceIsLocalAndOnlyNewChoicesCanBringItBack() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        try await f.choose([10, 11, 12])
        try await f.choose([13, 14, 15], merchant: "星月杂货")
        try await f.learn()
        let first = try #require(f.habits.suggestions.first { $0.source.merchant == "云朵小铺" })
        let preview = try await f.proposed(first)
        try await f.habits.change(.later(first), in: f.ledger)
        #expect(f.habits.suggestions.map(\.source.merchant) == ["星月杂货"])
        await #expect(throws: AgentFailure.stale) { try await f.ledger.enableRule(preview) }
        await f.ledger.lock().value
        #expect(f.habits.suggestions.isEmpty && !f.habits.ready)
        await f.ledger.load()
        await f.habits.refresh(in: f.ledger)
        #expect(f.habits.enabled && f.habits.hasDismissals && f.habits.suggestions.count == 1)
        try await f.post([f.bill("INFERRED-1", "4.80", at: "2025-01-04 10:00:00")])
        await f.habits.refresh(in: f.ledger)
        #expect(f.habits.suggestions.map(\.source.merchant) == ["星月杂货"])
        try await f.choose([16])
        await f.habits.refresh(in: f.ledger)
        let again = try #require(f.habits.suggestions.first)
        #expect(again.source == first.source && again.count == 4 && f.habits.suggestions.count == 2)
        try await f.habits.change(.mute(again), in: f.ledger)
        try await f.choose([17])
        await f.habits.refresh(in: f.ledger)
        #expect(f.habits.suggestions.map(\.source.merchant) == ["星月杂货"])
        let workspace = try f.ledger.reviewWorkspace(for: f.data.revision)
        let saved = try HabitPreferences.read(in: workspace)
        let text = String(decoding: try JSONEncoder().encode(saved), as: UTF8.self)
        for secret in [
            "星月杂货", "云朵小铺", "工资卡", "出差", "HABIT-", first.source.accountID, first.id,
            first.examples[0].id, first.category.id, first.source.scope,
        ] {
            #expect(!text.contains(secret))
        }
        try await f.habits.change(.resetDismissals, in: f.ledger)
        #expect(!f.habits.hasDismissals && f.habits.suggestions.map(\.count) == [5, 3])
        #expect(try await f.ledger.ruleBook().versions.isEmpty)
    }

    @Test func fewerChoicesAfterWithdrawalOrAgingDoNotBreakASnooze() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        try await f.choose([10, 11, 12, 13])
        try await f.choose([14])
        let last = try #require(try f.data.imports.batches.first?.id)
        try await f.learn()
        let hint = try #require(f.habits.suggestions.first)
        #expect(hint.count == 5)
        try await f.habits.change(.later(hint), in: f.ledger)
        try await f.ledger.save { try await $0.undoImport(last) }
        await f.habits.refresh(in: f.ledger)
        #expect(f.habits.suggestions.isEmpty)
        try f.setTime("2025-04-03 11:00:11")
        await f.habits.refresh(in: f.ledger)
        #expect(f.habits.suggestions.isEmpty)
        try await f.choose([15])
        await f.habits.refresh(in: f.ledger)
        #expect(f.habits.suggestions.first?.count == 4)
    }

    @Test func undoingARefundDoesNotTurnAnOldChoiceIntoANewReminder() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        try await f.choose([10, 11, 12])
        try await f.choose([13])
        try await f.post(["2025-01-04 15:00:00,云朵小铺,收入,1.20,工资卡,退款成功,LATEST-REFUND"])
        let event = try #require(try f.data.imports.pending.first)
        let purchase = try #require(try f.data.entries.first { $0.amountFen == 1320 })
        try await f.ledger.save { try await $0.resolveImport(event, as: .refund(expense: purchase.id)) }
        let refund = try #require(try f.data.entries.first { $0.kind == .refund })
        try await f.learn()
        let hint = try #require(f.habits.suggestions.first)
        #expect(hint.count == 3)
        try await f.habits.change(.later(hint), in: f.ledger)
        try await f.ledger.save { _ = try await $0.reverse(transactionID: refund.id) }
        await f.habits.refresh(in: f.ledger)
        #expect(try f.data.entries.first { $0.id == purchase.id }?.refundedFen == 0)
        #expect(f.habits.suggestions.isEmpty)
        try await f.choose([14])
        await f.habits.refresh(in: f.ledger)
        #expect(f.habits.suggestions.first?.count == 5)
    }

    @Test func anAlreadyRecordedFuturePurchaseIsNotANewChoiceWhenItsDateArrives() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        try await f.choose([10, 11, 12])
        try await f.choose([13])
        try f.setTime("2025-01-03 11:00:12")
        try await f.learn()
        let hint = try #require(f.habits.suggestions.first)
        #expect(hint.count == 3)
        try await f.habits.change(.later(hint), in: f.ledger)
        try f.setTime("2025-01-03 11:00:14")
        await f.habits.refresh(in: f.ledger)
        #expect(f.habits.suggestions.isEmpty)
        try await f.choose([14])
        await f.habits.refresh(in: f.ledger)
        #expect(f.habits.suggestions.first?.count == 5)
    }

    @Test func oldSuggestionsCannotSurviveOptOutMaskOrNewPermission() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        try await f.choose([10, 11, 12])
        try await f.learn()
        let original = try #require(f.habits.suggestions.first)
        let draft = try await f.proposed(original)
        try await f.habits.change(.learning(false), in: f.ledger)
        #expect(!f.habits.enabled && f.habits.suggestions.isEmpty)
        await #expect(throws: AgentFailure.stale) { try await f.ledger.enableRule(draft) }
        try await f.learn()
        await #expect(throws: AgentFailure.stale) { try await f.ledger.enableRule(draft) }
        await #expect(throws: AgentFailure.stale) { try await f.habits.change(.mute(original), in: f.ledger) }
        let hint = try #require(f.habits.suggestions.first)
        let current = try await f.proposed(hint)
        f.ledger.preferences.set(true, forKey: "maskAmounts")
        f.ledger.invalidateRules()
        #expect(!f.habits.ready && f.habits.suggestions.isEmpty)
        await #expect(throws: AgentFailure.stale) { try await f.ledger.enableRule(current) }
        f.ledger.preferences.set(false, forKey: "maskAmounts")
        await f.habits.refresh(in: f.ledger)
        await #expect(throws: AgentFailure.stale) { try await f.ledger.enableRule(current) }
        #expect(f.habits.suggestions.count == 1)
        #expect(try await f.ledger.ruleBook().versions.isEmpty)
    }

    @Test func restoredLedgerNeverInheritsConsentOrDraftAuthority() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        try await f.choose([10, 11, 12])
        try await f.learn()
        let hint = try #require(f.habits.suggestions.first)
        let plan = try await f.proposed(hint)
        let password = UUID().uuidString
        let bytes = try await f.ledger.exportBackup(password: password)
        let review = try await f.ledger.reviewBackup(bytes, password: password)
        try await f.ledger.restoreBackup(review, password: password)
        await f.habits.refresh(in: f.ledger)
        #expect(f.habits.ready && !f.habits.enabled && f.habits.suggestions.isEmpty)
        await #expect(throws: AgentFailure.stale) { try await f.ledger.enableRule(plan) }
        try await f.learn()
        let next = try #require(f.habits.suggestions.first)
        #expect(next.scope.binding != hint.scope.binding && next.count == 3)
        #expect(try await f.ledger.ruleBook().versions.isEmpty)
    }

    @Test func futureExpiredAndUntrustedSamplesAreExcludedAndApprovalChecksTheBoundaryAgain() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        try await f.choose([10, 11, 12])
        try f.setTime("2025-01-03 11:00:11")
        try await f.learn()
        #expect(f.habits.suggestions.isEmpty)
        try f.setTime("2025-01-05 12:00:00", reliable: false)
        await f.habits.refresh(in: f.ledger)
        #expect(f.habits.unavailable && f.habits.suggestions.isEmpty)
        try f.setTime("2025-04-03 11:00:10")
        await f.habits.refresh(in: f.ledger)
        let hint = try #require(f.habits.suggestions.first)
        let plan = try await f.proposed(hint)
        try f.setTime("2025-04-03 11:00:11")
        await #expect(throws: AgentFailure.stale) { try await f.ledger.enableRule(plan) }
        await f.habits.refresh(in: f.ledger)
        #expect(f.habits.suggestions.isEmpty)
        #expect(try await f.ledger.ruleBook().versions.isEmpty)
    }

    @Test func aRecentHabitLeavesOlderChoicesAndUnclassifiedHistoryInTheTrial() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        try await f.choose([10, 11, 12], "餐饮")
        try f.setTime("2025-05-05 12:00:00")
        let recent = (1...3).map {
            f.bill("SPRING-\($0)", "\($0).00", at: "2025-05-01 12:00:0\($0)")
        }
        let options = ImportOptions(categories: [2: "出差", 3: "出差", 4: "出差"])
        try await f.ledger.commitImport(f.preview(recent, options: options))
        try await f.learn()
        let hint = try #require(f.habits.suggestions.first)
        #expect(hint.category.id == "trip" && hint.count == 3)
        #expect(hint.examples.map(\.amountFen) == [300, 200, 100])
        let preview = try await f.proposed(hint)
        #expect(preview.samples.count == 7 && preview.hits == 1)
        try await f.ledger.enableRule(preview)
        #expect(try f.data.entries.filter { $0.category == "餐饮" }.count == 3)
        #expect(try f.data.entries.filter { $0.category == "出差" }.count == 3)
        #expect(try f.data.entries.filter { $0.category == nil }.count == 1)
    }

    @Test func previewMayChangeCategoryAndLimitsButCannotSwitchSourceOrBypassTheLedger() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        try await f.choose([10, 11, 12])
        try await f.choose([13], account: "备用卡")
        try await f.learn()
        let book = try await f.ledger.ruleBook()
        let hint = try #require(f.habits.suggestions.first)
        let another = try #require(book.sources.first { $0.accountName == "备用卡" })
        let wrong = RuleDraft(source: another, category: hint.category, singleFen: 900, monthlyFen: 6000, days: 7)
        #expect(throws: AgentFailure.stale) { try book.preview(wrong, suggestion: hint) }
        let target = try #require(book.categories.first { $0.id == "tea" })
        let changed = RuleDraft(source: hint.source, category: target, singleFen: 900, monthlyFen: 6000, days: 7)
        let preview = try book.preview(changed, suggestion: hint)
        try await f.ledger.enableRule(preview)
        let granted = try #require(try await f.ledger.ruleBook().versions.first)
        #expect(granted.category == target && granted.singleFen == 900 && granted.monthlyFen == 6000)
        #expect(granted.expires == granted.granted + 7 * 86400)
        #expect(try f.data.entries.filter { $0.category == "出差" }.count == 4)
    }
}
