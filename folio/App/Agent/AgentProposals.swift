import Foundation

extension AgentCoordinator {
    /// Only this selection is in scope for a proposal. The adapter gets a fresh,
    /// typed alias and a count or reason, never the proposed edits or approval.
    static func propose(
        _ selection: [AgentChange], in book: AgentActionBook,
        using model: any AgentModel = SimulatedAgentModel(), now: Date = Date()
    ) async throws -> AgentPlan {
        guard (1...20).contains(selection.count) else { throw AgentFailure.invalidRequest }
        let differences = try selection.map { try book.difference(for: $0) }
        let plan = try AgentPlan(book: book, changes: differences, now: now)
        guard !plan.isUndo else { throw AgentFailure.invalidRequest }
        let offer: AgentCall
        let facts: AgentTurn.Observation
        switch plan.kind {
        case .classify:
            offer = AgentCall(.proposeCategory)
            facts = .categorySelection(count: differences.count)
        case .link, .refund:
            offer = AgentCall(.proposeReview)
            facts = .finding(plan.kind == .link ? .link : .refund)
        }
        try Task.checkCancellation()
        let reply = try await model.next(AgentTurn(offers: [offer], observations: [facts]))
        try Task.checkCancellation()
        guard case .request(offer) = reply else { throw AgentFailure.invalidRequest }
        // A proposal always terminates this turn. No follow-up tool can commit it.
        return plan
    }

    static func proposeUndo(_ ids: [String], in book: AgentActionBook) throws -> AgentPlan {
        let selected = try ids.map { try book.difference(for: .undo(request: $0)) }
        return try AgentPlan(book: book, changes: selected, now: Date())
    }
}
