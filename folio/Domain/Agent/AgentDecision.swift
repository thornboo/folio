import Foundation

extension AgentFinding {
    var proposal: AgentChange? {
        guard let transactionID else { return nil }
        switch kind {
        case .refund: return .refund(event: eventID, transaction: transactionID)
        case .link: return .link(event: eventID, transaction: transactionID)
        case .review, .ambiguous, .possibleReturn: return nil
        }
    }
}

enum AgentEffect: String, Sendable {
    case classify, link, refund
}

/// Commands are resolved locally. Undo is only constructed by the native history view.
enum AgentChange: Equatable, Sendable {
    case classify(transaction: String, category: String, picked: Bool = false)
    case link(event: String, transaction: String)
    case refund(event: String, transaction: String)
    case undo(request: String)

    /// True only for a deliberate choice in the native category picker.
    /// Accepting one or all proposed labels is not a training example.
    var pickedCategory: Bool {
        if case .classify(_, _, let picked) = self { return picked }
        return false
    }
}

struct AgentReceipt: Identifiable, Sendable {
    struct Rule: Sendable {
        let grantID: String
        let ruleID: String
        let merchant: String
        let revision: Int
        let cycleStart: String
    }

    let id: String
    let groupID: String
    let kind: AgentEffect
    let transactionID: String
    let eventID: String?
    let linkID: String?
    let refundID: String?
    let postingID: String?
    let categoryID: String?
    let oldCategoryID: String?
    let categoryPath: String?
    let priorPath: String?
    let amountFen: Int64
    let created: Date
    let sourceSnapshot: Data
    let undone: Bool
    let rule: Rule?
}

/// The native preview and the transaction revalidation use the very same facts.
struct AgentDifference: Sendable, Identifiable {
    let action: AgentChange
    let kind: AgentEffect
    let entry: LedgerEntry
    let sourceSnapshot: Data
    var category: LedgerCategory?
    var event: ImportEvidence?
    var reversing: AgentReceipt?

    var id: String { reversing?.id ?? event?.id ?? entry.id }
    var amountFen: Int64 { reversing?.amountFen ?? event?.line.amountFen ?? entry.amountFen }
    var refundDelta: Int64 { kind == .refund ? (reversing == nil ? amountFen : -amountFen) : 0 }
    var categoryBefore: String { entry.category ?? "未分类" }
    var categoryAfter: String { category?.path ?? reversing?.priorPath ?? "未分类" }
}

/// One immutable group for the exact selected rows and their order. No approval
/// is serialized here. A new selection gets a new group and new request IDs.
struct AgentPlan: Identifiable, Sendable {
    let steps: AgentStepGroup
    let revision: UUID
    let changes: [AgentDifference]
    let expires: Int64
    let deadline: ContinuousClock.Instant
    var id: UUID { steps.id }
    var isUndo: Bool { steps.isUndo }
    var kind: AgentEffect { changes[0].kind }

    init(book: AgentActionBook, changes: [AgentDifference], now: Date) throws {
        guard let first = changes.first, (1...20).contains(changes.count),
            first.kind == .classify || changes.count == 1,
            Set(changes.map(\.entry.id)).count == changes.count,
            changes.allSatisfy({
                $0.kind == first.kind && ($0.reversing == nil) == (first.reversing == nil)
                    && $0.reversing?.groupID == first.reversing?.groupID
            })
        else { throw AgentFailure.invalidRequest }
        revision = book.snapshot.revision
        let id = UUID()
        let requests = changes.map { _ in UUID() }
        let expiry = Int64(now.timeIntervalSince1970) + 300
        let undo = first.reversing != nil
        let digest = AgentDigest.group(
            binding: book.binding, task: book.taskID, group: id, revision: revision,
            expiry: expiry, undo: undo, requests: requests, changes: changes)
        steps = AgentStepGroup(
            binding: book.binding, taskID: book.taskID, id: id, requests: requests, digest: digest, isUndo: undo)
        expires = expiry
        deadline = .now.advanced(by: .seconds(300))
        self.changes = changes
    }

    func checkExpiry() throws {
        guard Date().timeIntervalSince1970 < Double(expires), ContinuousClock.now < deadline else {
            throw AgentFailure.stale
        }
    }

    func validate(in book: AgentActionBook) throws -> [AgentDifference] {
        let actual = try changes.map { try book.difference(for: $0.action) }
        let digest = AgentDigest.group(
            binding: book.binding, task: book.taskID, group: id, revision: revision, expiry: expires,
            undo: isUndo, requests: steps.requests, changes: actual)
        guard steps.digest == digest else { throw AgentFailure.stale }
        return actual
    }
}
