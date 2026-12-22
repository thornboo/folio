import Foundation

/// Proof of one still-current human choice, never inferred from a lock bit.
struct CategoryChoice: Hashable, Sendable {
    /// A choice can regain eligibility later without becoming a new user action.
    struct History: Sendable {
        let selections: [CategoryChoice: Int64]
        let recordedThrough: Int64
    }

    let transactionID: String
    let postingID: String
    let operationID: String
    let categoryID: String
}

/// A short-lived explanation, not a grant. No examples are stored outside the ledger.
struct RuleSuggestion: Identifiable, Equatable, Sendable {
    struct Example: Identifiable, Equatable, Sendable {
        let id: String
        let day: String
        let occurredAt: Date
        let amountFen: Int64
    }

    static let window: Int64 = 90 * 86_400
    static let minimum = 3
    let scope: RuleScope
    let preferencesID: UUID
    let source: RuleSource
    let category: LedgerCategory
    let count: Int
    let examples: [Example]
    let evidenceID: String
    let newestChoice: Int64
    let recordedThrough: Int64

    var id: String { source.id }
}

extension RuleBook {
    /// Consider only exact scopes that have never had a rule, even a paused
    /// or expired one. One conflicting explicit choice suspends the suggestion.
    func suggestions(from history: CategoryChoice.History, preferencesID: UUID) -> [RuleSuggestion] {
        let choices = history.selections
        guard trusted, choices.count >= RuleSuggestion.minimum else { return [] }
        let reserved = Set(versions.map(\.source.id))
        let available = Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0) })
        var result = [RuleSuggestion]()
        for source in sources where !reserved.contains(source.id) {
            var samples = [RuleSuggestion.Example]()
            var proof = [String]()
            var newest: Int64 = 0
            var seen = Set<String>()
            var targets = Set<String>()
            for entry in examples(for: source) {
                guard let detail = entry.classification, detail.locked, !detail.archived,
                    let category = detail.categoryID, let operation = detail.operationID,
                    entry.refundedFen == 0, entry.amountFen > 0, entry.splitID == nil,
                    (now - RuleSuggestion.window...now).contains(Int64(entry.occurredAt.timeIntervalSince1970)),
                    let sequence = choices[
                        CategoryChoice(
                            transactionID: entry.id, postingID: detail.postingID,
                            operationID: operation, categoryID: category)],
                    seen.insert(entry.id).inserted
                else { continue }
                targets.insert(category)
                if targets.count > 1 { break }
                newest = max(newest, sequence)
                proof.append(operation)
                if samples.count < RuleSuggestion.minimum {
                    samples.append(
                        .init(
                            id: entry.id, day: entry.businessDay, occurredAt: entry.occurredAt,
                            amountFen: entry.amountFen))
                }
            }
            guard targets.count == 1, let id = targets.first, let category = available[id],
                seen.count >= RuleSuggestion.minimum
            else { continue }
            result.append(
                RuleSuggestion(
                    scope: scope, preferencesID: preferencesID, source: source, category: category,
                    count: seen.count, examples: samples, evidenceID: StatementValues.digest([id] + proof),
                    newestChoice: newest, recordedThrough: history.recordedThrough))
        }
        return result.sorted {
            if $0.count != $1.count { return $0.count > $1.count }
            if $0.examples.first?.day != $1.examples.first?.day {
                return ($0.examples.first?.day ?? "") > ($1.examples.first?.day ?? "")
            }
            return $0.id < $1.id
        }
    }
}
