import Foundation
import Testing

@testable import folio

private actor DelayedAnswer: AgentModel {
    private var gate: CheckedContinuation<Void, Never>?

    func next(_ turn: AgentTurn) async throws -> AgentReply {
        guard let one = turn.offers.first else { return .finish }
        await withCheckedContinuation { gate = $0 }
        return .request(one)
    }

    func waitForRequest() async throws {
        for _ in 0..<300 {
            if gate != nil { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw AgentFailure.failed
    }

    func resume() {
        gate?.resume()
        gate = nil
    }
}

@MainActor
struct QuestionSessionTests {
    private func ready(_ fixture: ModelFixture) async throws -> LedgerSession {
        let ledger = LedgerSession(file: fixture.file, modelTransport: ModelUITestTransport())
        await ledger.load()
        try await ledger.save { store in
            let id = try await store.addAccount(name: "测试卡", kind: .bank, openingFen: 100000)
            try await store.record(.init(kind: .expense, amountFen: 2499, accountID: id, memo: "本机咖啡"))
        }
        return ledger
    }

    @Test func askingAgainAfterAPostAndReversalRecomputesBothMoneyAndEvidence() async throws {
        let fixture = try ModelFixture()
        let ledger = try await ready(fixture)
        defer { fixture.finish(ledger) }
        let conversation = QuestionSession()
        guard case .ready(let initial) = ledger.state else { throw AgentFailure.stale }
        let bank = try #require(initial.accounts.first)
        let coffee = try #require(initial.entries.first)
        func check(_ total: Int64, _ ids: Set<String>) async throws {
            #expect(conversation.history(in: ledger).isEmpty)
            await conversation.ask("我今天用测试卡花了多少钱？", in: ledger)
            let exchanges = conversation.history(in: ledger)
            #expect(exchanges.count == 1 && exchanges.first?.assisted == false)
            guard case .answer(let response) = exchanges.last?.response else {
                Issue.record("Could not answer against the refreshed ledger")
                return
            }
            #expect(response.amountFen == total)
            #expect(Set(response.evidence.flatMap(\.entryIDs)) == ids)
        }
        try await check(2499, [coffee.id])
        try await ledger.save { store in
            try await store.record(
                .init(kind: .expense, amountFen: 1680, accountID: bank.id, channel: "支付宝", memo: "加餐"))
        }
        guard case .ready(let posted) = ledger.state else { throw AgentFailure.stale }
        let meal = try #require(posted.entries.first { $0.id != coffee.id })
        try await check(4179, [coffee.id, meal.id])
        try await ledger.save { store in _ = try await store.reverse(transactionID: meal.id) }
        try await check(2499, [coffee.id])
        #expect(try await fixture.vault.preferences().month.attempts == 0)
    }

    @Test func transcriptIsPerViewBoundedAndDoesNotSurviveANewRead() async throws {
        let fixture = try ModelFixture()
        let ledger = try await ready(fixture)
        defer { fixture.finish(ledger) }
        let conversation = QuestionSession()
        let other = QuestionSession()
        await conversation.ask("今天本机咖啡花了多少", in: ledger)
        guard case .answer(let result) = conversation.history(in: ledger).first?.response else {
            Issue.record("No local answer")
            return
        }
        #expect(result.amountFen == 2499 && result.evidence.first?.entryIDs.count == 1)
        #expect(other.history(in: ledger).isEmpty)
        for _ in 0..<12 { await conversation.ask("我这个月的消费", in: ledger) }
        #expect(conversation.history(in: ledger).count == 12)
        #expect(conversation.history(in: ledger).allSatisfy { !$0.assisted && !$0.text.contains("本机咖啡") })
        #expect(try await fixture.vault.preferences().month.attempts == 0)
        #expect(
            !ledger.preferences.dictionaryRepresentation().values.contains { String(describing: $0).contains("本机咖啡") })
        await ledger.load()
        #expect(conversation.history(in: ledger).isEmpty)
        await conversation.ask("那昨天呢？", in: ledger)
        guard case .clarify = conversation.history(in: ledger).first?.response else {
            Issue.record("Unexpected carryover")
            return
        }
        conversation.clear()
        #expect(conversation.history(in: ledger).isEmpty)
    }

    enum Invalidation: CaseIterable { case hide, lock, edit, clear, limit, cancel }

    @Test(arguments: Invalidation.allCases)
    func staleResultsCannotRepopulateTheChat(_ reason: Invalidation) async throws {
        let fixture = try ModelFixture()
        let ledger = try await ready(fixture)
        defer { fixture.finish(ledger) }
        let conversation = QuestionSession()
        let slow = DelayedAnswer()
        let task = Task { await conversation.ask("本月支出", in: ledger, using: slow) }
        try await slow.waitForRequest()
        #expect(conversation.busy)
        await conversation.ask("收入", in: ledger)
        #expect(conversation.history(in: ledger).isEmpty)
        switch reason {
        case .hide: ledger.preferences.set(true, forKey: "maskAmounts")
        case .lock: await ledger.lock().value
        case .edit: try await ledger.save { try await $0.savePlanning(.init(emergencyFen: 1)) }
        case .clear: conversation.clear()
        case .limit: ledger.preferences.set(1, forKey: "smallExpenseLimitFen")
        case .cancel: task.cancel()
        }
        await slow.resume()
        await task.value
        #expect(conversation.history(in: ledger).isEmpty && !conversation.busy)
        if reason == .hide {
            await conversation.ask("小额消费", in: ledger)
            ledger.preferences.set(false, forKey: "maskAmounts")
            #expect(conversation.history(in: ledger).isEmpty)
        }
    }

    @Test func anAuthorizedModelCanClassifyButOnlyLocalEvidenceDeterminesTheAmount() async throws {
        let fixture = try ModelFixture()
        let ledger = try await ready(fixture)
        defer { fixture.finish(ledger) }
        let models = ledger.models
        let binding = try #require(ledger.modelBinding)
        let settings = try await fixture.allow(fixture.add(), binding: binding)
        try await models.reload()
        var permission = try #require(settings.permission)
        permission.allowsQuestionTopics = true
        try await models.edit(.permission(permission))
        let text = "今天测试卡本机咖啡花了多少钱？"
        try models.prepareQuestion(in: ledger, sketch: #require(QuestionSketch(text)))
        let preview = try #require(models.preview)
        let conversation = QuestionSession()
        await conversation.ask(text, in: ledger, owner: preview.id)
        #expect(conversation.history(in: ledger).isEmpty)
        try await models.send(preview.id, in: ledger)
        await conversation.ask(text, in: ledger, owner: preview.id)
        let first = try #require(conversation.history(in: ledger).first)
        #expect(first.assisted && first.text == text)
        guard case .answer(let result) = first.response else {
            Issue.record("Missing model-assisted answer")
            return
        }
        #expect(result.amountFen == 2499)
        models.discard(preview.id)
        await conversation.ask(text, in: ledger, owner: preview.id)
        #expect(conversation.history(in: ledger).count == 1)
        #expect(try await fixture.vault.preferences().month.attempts == 1)
        #expect(try await ledger.actionBook().history.isEmpty)
    }
}
