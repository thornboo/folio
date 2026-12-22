import Foundation
import Observation

struct QuestionReply: Sendable {
    let query: LedgerQuestion
    let answer: QuestionAnswer
}

extension AgentCoordinator {
    /// Trial amounts, account names and the result stay inside the host.
    static func funding(
        in snapshot: LedgerSnapshot, limitFen: Int64 = Int64(SmallSpending.defaultLimit),
        using model: any AgentModel = SimulatedAgentModel()
    ) async throws -> FundingBasis {
        try Task.checkCancellation()
        guard !snapshot.accounts.isEmpty else { throw QuestionClarification("先添加一个现金或银行卡账户，再来做计划。") }
        var basis: FundingBasis?
        try await round([AgentCall(.funding)], using: model) { _ in
            basis = try FundingBasis(snapshot: snapshot, limitFen: limitFen)
            return .planned
        }
        guard let basis else { throw AgentFailure.invalidRequest }
        return basis
    }

    /// One read capability with no arguments. Only the host sees the sentence,
    /// its local conversation context, or the evidence behind an answer.
    static func answer(
        _ text: String, in snapshot: LedgerSnapshot, following previous: LedgerQuestion? = nil,
        limitFen: Int64 = Int64(SmallSpending.defaultLimit), suggested: QuestionIntent? = nil,
        using model: any AgentModel = SimulatedAgentModel()
    ) async throws -> QuestionReply {
        try Task.checkCancellation()
        guard !snapshot.isEmpty else { throw QuestionClarification("先添加一个账户，再来查账。") }
        let query = try QuestionParser.parse(text, in: snapshot, following: previous, suggested: suggested)
        var result: QuestionAnswer?
        try await round([AgentCall(.question)], using: model) { _ in
            result =
                try query.intent.usesPeriod
                ? QuestionLedger.answer(query, in: snapshot, limitFen: limitFen)
                : QuestionPlan.answer(query, in: snapshot)
            return .answered
        }
        guard let result else { throw AgentFailure.invalidRequest }
        return QuestionReply(query: query, answer: result)
    }
}

struct QuestionExchange: Identifiable, Sendable {
    enum Response: Sendable {
        case answer(QuestionAnswer)
        case plan(FundingPlan)
        case clarify(String)
    }
    let id = UUID()
    let text: String
    let response: Response
    let assisted: Bool
}

/// Per navigation session. Never write a transcript into the ledger, backups,
/// preferences, review jobs or provider history.
@MainActor @Observable
final class QuestionSession {
    private var key: FinancialAnalysis.Key?
    private var exchanges = [QuestionExchange]()
    private var previous: LedgerQuestion?
    private var request: UUID?
    var busy: Bool { request != nil }

    private var lastTrial: FundingIntent? {
        guard case .plan(let plan) = exchanges.last?.response else { return nil }
        return plan.intent
    }

    func history(in ledger: LedgerSession) -> [QuestionExchange] {
        guard let key, key == ledger.analysisKey else { return [] }
        return exchanges
    }

    func followUps(in ledger: LedgerSession) -> [String] {
        guard let key, key == ledger.analysisKey else { return [] }
        if let lastTrial {
            let alternatives = [
                "再存500元，每天能花多少？", "每天花80元，还能存多少？", "本期最多能存多少钱？", "帮我做个资金计划",
            ]
            return Array(alternatives.filter { FundingQuestion.parse($0) != lastTrial }.prefix(3))
        }
        guard let previous else { return ["本月收支", "最近小额消费", "还能花多少？"] }
        guard let period = previous.period else {
            switch previous.intent {
            case .available: return ["账户余额", "有哪些待付账单？", "本月收支"]
            case .due, .debt: return ["每天还能花多少？", "本月还款", "本月收支"]
            default: return ["本月收支", "每天还能花多少？", "有哪些待付账单？"]
            }
        }
        var options = [String]()
        if period.label == "本月" { options.append("那上个月呢？") }
        if previous.comparison == nil { options.append("和上期比呢？") }
        if previous.filter.channel != nil {
            options.append("全部渠道呢？")
        } else if previous.filter.byChannel == nil && [.expenses, .small, .income, .refunds].contains(previous.intent) {
            options.append("按渠道看")
        } else {
            options.append("只看支付宝")
        }
        if previous.intent == .expenses, previous.filter.byChannel == nil { options.append("最大的一笔呢？") }
        return Array(options.prefix(3))
    }

    func clear() {
        request = nil
        key = nil
        previous = nil
        exchanges = []
    }

    func ask(
        _ text: String, in ledger: LedgerSession, owner: UUID? = nil,
        using model: any AgentModel = SimulatedAgentModel()
    ) async {
        if key != ledger.analysisKey { clear() }
        guard !busy, !Task.isCancelled, let current = ledger.analysisKey, case .ready(let snapshot) = ledger.state
        else {
            return
        }
        let suggestion = owner.flatMap { ledger.models.questionIntent(owner: $0, in: ledger) }
        guard owner == nil || suggestion != nil else { return }
        key = current
        let token = UUID()
        request = token
        defer { if request == token { request = nil } }

        let response: QuestionExchange.Response
        var next: LedgerQuestion?
        do {
            if let intent = FundingQuestion.parse(text, previous: lastTrial, window: snapshot.plan.window),
                intent != .balanced || !OutlookQuestion.hasHorizon(QuestionTerms.normalized(text))
            {
                guard owner == nil else { return }
                let basis = try await AgentCoordinator.funding(in: snapshot, limitFen: current.limitFen, using: model)
                response = .plan(try FundingPlan(intent, basis: basis))
            } else {
                let result = try await AgentCoordinator.answer(
                    text, in: snapshot, following: previous, limitFen: current.limitFen, suggested: suggestion,
                    using: model
                )
                if case .outlook = result.query.measure {
                    next = nil
                } else {
                    next = result.query
                }
                response = .answer(result.answer)
            }
        } catch is CancellationError {
            return
        } catch is QuestionClarification
            where FundingQuestion.isPlanning(text) && !OutlookQuestion.hasHorizon(QuestionTerms.normalized(text))
            && (try? QuestionTerms(text)) != nil
        {
            let period = snapshot.plan.window.usesPayday ? "到下次发薪前" : "从今天起的 30 天"
            response = .clarify("这里只做\(period)的试算。可以问「再存500元，每天能花多少？」或「每天花80元，还能存多少？」")
        } catch let error as LocalizedError {
            response = .clarify(error.errorDescription ?? "请换一种说法。")
        } catch {
            response = .clarify("这次没有算出可靠的结果，请核对查询范围或稍后再试。")
        }

        guard !Task.isCancelled, request == token, current == ledger.analysisKey else { return }
        if let owner, ledger.models.questionIntent(owner: owner, in: ledger) != suggestion { return }
        previous = next
        exchanges.append(
            QuestionExchange(text: String(text.prefix(200)), response: response, assisted: suggestion != nil))
        if exchanges.count > 12 { exchanges.removeFirst() }
    }
}
