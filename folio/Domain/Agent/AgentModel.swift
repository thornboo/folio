import Foundation

enum AgentFailure: Error, Equatable {
    case invalidRequest, invalidCheckpoint, stale, busy, cancelled, failed, verifying
}

enum AgentTool: String, Sendable, CaseIterable {
    case summary = "review.summary"
    case candidates = "review.candidates"
    case small = "spending.small"
    case available = "plan.available"
    case simulate = "plan.simulate"
    case forecast = "plan.forecast"
    case funding = "plan.funding"
    case compareSpending = "spending.compare"
    case wishImpact = "wish.impact"
    case question = "ledger.question"
    case proposeCategory = "category.propose"
    case proposeReview = "review.propose"
}

/// The model sees a one-use alias, never a transaction ID, merchant, amount or account.
struct AgentCall: Equatable, Sendable {
    let tool: AgentTool
    let alias: UUID

    init(_ tool: AgentTool, alias: UUID = UUID()) {
        self.tool = tool
        self.alias = alias
    }
}

struct AgentTurn: Sendable {
    enum Observation: Sendable, Equatable {
        case summary(pending: Int)
        case finding(AgentFinding.Kind)
        case small(count: Int)
        case available(Bool)
        case simulated
        case forecasted
        case planned
        case compared
        case answered
        case categorySelection(count: Int)
    }

    let offers: [AgentCall]
    let observations: [Observation]
}

enum AgentReply: Sendable {
    case request(AgentCall)
    case finish
}

protocol AgentModel: Sendable {
    func next(_ turn: AgentTurn) async throws -> AgentReply
}

/// Deterministic and fully offline. No network client, credentials or free-form instructions.
struct SimulatedAgentModel: AgentModel {
    func next(_ turn: AgentTurn) async throws -> AgentReply {
        try Task.checkCancellation()
        guard !turn.offers.isEmpty else { return .finish }
        let tool: AgentTool
        switch turn.observations.first {
        case nil:
            if turn.offers.contains(where: { $0.tool == .summary }) {
                tool = .summary
            } else if turn.offers.contains(where: { $0.tool == .available }) {
                tool = .available
            } else if turn.offers.contains(where: { $0.tool == .forecast }) {
                tool = .forecast
            } else if turn.offers.contains(where: { $0.tool == .question }) {
                tool = .question
            } else if turn.offers.contains(where: { $0.tool == .funding }) {
                tool = .funding
            } else {
                tool = .simulate
            }
        case .summary(let pending) where turn.observations.count <= pending:
            tool = .candidates
        case .categorySelection(let count) where (1...20).contains(count):
            tool = .proposeCategory
        case .finding(.link), .finding(.refund):
            tool = .proposeReview
        case .available:
            tool = .small
        case .forecasted:
            tool = turn.observations.count == 1 ? .compareSpending : .wishImpact
        default:
            throw AgentFailure.invalidRequest
        }
        guard let call = turn.offers.first(where: { $0.tool == tool }) else { throw AgentFailure.invalidRequest }
        return .request(call)
    }
}
