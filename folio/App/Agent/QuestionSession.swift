import Foundation
import Observation

struct QuestionReply: Sendable {
    let query: LedgerQuestion
    let answer: QuestionAnswer
}

extension AgentCoordinator {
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

    func history(in ledger: LedgerSession) -> [QuestionExchange] {
        guard let key, key == ledger.analysisKey else { return [] }
        return exchanges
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
            let result = try await AgentCoordinator.answer(
                text, in: snapshot, following: previous, limitFen: current.limitFen, suggested: suggestion, using: model
            )
            next = result.query
            response = .answer(result.answer)
        } catch is CancellationError {
            return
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
