import Foundation
import GRDB
import Observation

/// Only the native confirmation handler can create this single-use authorization.
/// The database queue consumes it synchronously. The main actor can revoke it
/// while a write is waiting for the queue, e.g. when protected data locks.
final class AgentApproval: @unchecked Sendable {
    let plan: AgentPlan
    private let destination: ObjectIdentifier
    private let lock = NSLock()
    private var valid = true

    fileprivate init(plan: AgentPlan, ledger: LedgerStore) {
        self.plan = plan
        destination = ObjectIdentifier(ledger.queue)
    }

    func invalidate() { lock.withLock { valid = false } }

    func consume(on queue: DatabaseQueue) throws {
        try lock.withLock {
            guard valid, destination == ObjectIdentifier(queue) else { throw AgentFailure.stale }
            valid = false
            try plan.checkExpiry()
        }
    }
}

@MainActor @Observable
final class AgentDecisionSession {
    private(set) var book: AgentActionBook?
    private(set) var preview: AgentPlan?
    private(set) var busy = false
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var approval: AgentApproval?
    @ObservationIgnored private var previewFocus: AgentFocus?

    func clear() {
        generation = UUID()
        approval?.invalidate()
        preview = nil
        previewFocus = nil
        book = nil
    }

    func load(from ledger: LedgerSession) async throws {
        clear()
        let token = generation
        let current = try await ledger.actionBook()
        guard token == generation else { throw AgentFailure.stale }
        book = current
    }

    func cancelPreview() {
        guard !busy else { return }
        generation = UUID()
        preview = nil
        previewFocus = nil
    }

    func prepare(
        _ selection: [AgentChange], in ledger: LedgerSession, focus: AgentFocus? = nil,
        using model: any AgentModel = SimulatedAgentModel()
    ) async throws {
        guard let book, !busy else { throw AgentFailure.stale }
        if let focus {
            try ledger.validateFocus(focus)
            guard book.snapshot.revision == focus.revision, book.binding == focus.binding, focus.allows(selection)
            else { throw AgentFailure.stale }
        }
        cancelPreview()
        let token = generation
        let plan = try await AgentCoordinator.propose(selection, in: book, using: model)
        guard token == generation else { throw AgentFailure.stale }
        if let focus { try ledger.validateFocus(focus) }
        _ = try ledger.verifyActionScope(revision: plan.revision, binding: plan.steps.binding)
        previewFocus = focus
        preview = plan
    }

    func prepareUndo(_ requests: [String], in ledger: LedgerSession) throws {
        guard let book, !busy else { throw AgentFailure.stale }
        cancelPreview()
        _ = try ledger.verifyActionScope(revision: book.snapshot.revision, binding: book.binding)
        preview = try AgentCoordinator.proposeUndo(requests, in: book)
    }

    /// The caller supplies only the ID displayed on the confirmation screen.
    /// Never reuse the proposal's authority on error or after editing the selection.
    func confirm(_ id: UUID, in ledger: LedgerSession) async throws {
        guard !busy, let plan = preview, plan.id == id, book?.taskID == plan.steps.taskID else {
            throw AgentFailure.stale
        }
        busy = true
        defer { busy = false }
        let token = generation
        defer {
            if generation == token {
                preview = nil
                previewFocus = nil
            }
        }
        try plan.checkExpiry()
        if let previewFocus { try ledger.validateFocus(previewFocus) }
        let scope = try ledger.verifyActionScope(revision: plan.revision, binding: plan.steps.binding)
        let device = try await AgentTaskStore.open(scope)
        defer { try? device.close() }
        try await device.stage(plan.steps)
        try Task.checkCancellation()
        guard generation == token, preview?.id == id else { throw AgentFailure.stale }
        if let previewFocus { try ledger.validateFocus(previewFocus) }
        _ = try ledger.verifyActionScope(revision: plan.revision, binding: scope.binding)
        try await ledger.save { store in
            let ticket = AgentApproval(plan: plan, ledger: store)
            approval = ticket
            ledger.agentApproval = ticket
            defer {
                ticket.invalidate()
                approval = nil
                if ledger.agentApproval === ticket { ledger.agentApproval = nil }
            }
            try await store.submitAgentDecision(ticket)
        }
        // A late cancellation or failed refresh may follow a commit. Keep the
        // staged IDs for reconciliation when the ledger is next available.
        guard generation == token, case .ready(let updated) = ledger.state, updated.revision != plan.revision else {
            throw AgentFailure.verifying
        }
        book = nil
        do { try await device.finish(plan.steps) } catch { throw AgentFailure.verifying }
    }
}
