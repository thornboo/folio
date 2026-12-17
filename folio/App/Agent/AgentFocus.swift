import Foundation

/// An in-memory selection, never an approval or a provider argument. A group
/// keeps its exact members even when another group has the same count.
struct AgentFocus: Identifiable, Sendable {
    enum Selection: Sendable {
        case evidence([AgentFinding])
        case spending(merchant: String?, entries: Set<String>, totalFen: Int64)
    }

    let id = UUID()
    let revision: UUID
    let binding: UUID
    let reportID: UUID
    let selection: Selection
    let alias: String?

    var single: AgentFinding? {
        guard case .evidence(let findings) = selection, findings.count == 1 else { return nil }
        return findings[0]
    }

    var expenseIDs: Set<String>? {
        guard case .spending(_, let ids, _) = selection else { return nil }
        return ids
    }

    func allows(_ changes: [AgentChange]) -> Bool {
        guard !changes.isEmpty else { return false }
        switch selection {
        case .evidence(let findings):
            return changes.count == 1 && findings.contains { $0.proposal == changes[0] }
        case .spending(_, let entries, _):
            return changes.allSatisfy {
                guard case .classify(let id, _, _) = $0 else { return false }
                return entries.contains(id)
            }
        }
    }
}

extension AgentReport {
    /// Bind aliases before ranking, while the full prompt order is available.
    /// Neither the merchant nor any of the IDs below is part of the wire format.
    func focuses(for prompt: ModelPrompt, revision: UUID, binding: UUID) throws -> [String: AgentFocus] {
        let byTopic = Dictionary(grouping: findings, by: \.kind.modelTopic)
        var repeated = frequentGroups.makeIterator()
        var result = [String: AgentFocus]()
        for choice in prompt.choices {
            let selection: AgentFocus.Selection
            switch choice.topic {
            case .small:
                guard choice.count == small.entries.count else { throw AgentFailure.stale }
                selection = smallSelection
            case .repeated:
                guard let group = repeated.next(), group.entries.count == choice.count else { throw AgentFailure.stale }
                selection = .spending(
                    merchant: group.id, entries: Set(group.entries.map(\.id)), totalFen: group.totalFen)
            default:
                guard let items = byTopic[choice.topic], items.count == choice.count else { throw AgentFailure.stale }
                selection = .evidence(items)
            }
            result[choice.id] = AgentFocus(
                revision: revision, binding: binding, reportID: reviewID, selection: selection, alias: choice.id)
        }
        return result
    }

    var frequentGroups: [SmallSpending.Group] {
        Array(
            small.groups.filter { !$0.id.isEmpty && $0.entries.count > 1 }
                .sorted { $0.entries.count > $1.entries.count }.prefix(3))
    }

    var smallSelection: AgentFocus.Selection {
        .spending(merchant: nil, entries: Set(small.entries.map(\.id)), totalFen: small.totalFen)
    }
}

extension LedgerSession {
    func validateFocus(_ focus: AgentFocus) throws {
        guard case .ready(let snapshot, let report) = agent.state, snapshot.revision == focus.revision,
            report.reviewID == focus.reportID, models.recognizes(focus)
        else { throw AgentFailure.stale }
        _ = try verifyActionScope(revision: focus.revision, binding: focus.binding)
    }
}
