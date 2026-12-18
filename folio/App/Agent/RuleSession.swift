import Foundation
import GRDB
import UIKit

/// Wall time chooses the accounting month. Monotonic time prevents an open
/// session from jumping to a different month by editing the device clock.
struct RuleClock: Sendable {
    struct Reading: Sendable {
        let seconds: Int64
        let reliable: Bool
    }

    private let anchor = Date.now
    private let start = ContinuousClock.now
    #if DEBUG
        var fixture: (@Sendable () -> Reading)?
    #endif

    func read() -> Reading {
        #if DEBUG
            if let fixture { return fixture() }
        #endif
        let now = Date.now
        let elapsed = Double(start.duration(to: .now).components.seconds)
        return Reading(
            seconds: Int64(now.timeIntervalSince1970),
            reliable: abs(now.timeIntervalSince(anchor) - elapsed) < 5)
    }
}

/// Like AgentApproval, this is an in-process, single-use authorization. A rule
/// never receives authority to record a purchase or to change an existing one.
final class RulePermit: @unchecked Sendable {
    let scope: RuleScope
    private let queue: ObjectIdentifier
    private let clock: RuleClock
    private let deadline = ContinuousClock.now.advanced(by: .seconds(300))
    private let lock = NSLock()
    private enum State { case ready, consumed, invalid }
    private var state = State.ready

    fileprivate init(_ scope: RuleScope, store: LedgerStore, clock: RuleClock) {
        self.scope = scope
        self.queue = ObjectIdentifier(store.queue)
        self.clock = clock
    }

    func invalidate() { lock.withLock { state = .invalid } }

    /// A single foreground approval can cover several provider groups in one
    /// database write. Its clock and scope stay fixed across those groups.
    struct ImportGrant {
        let scope: RuleScope
        let now: Int64

        fileprivate init(scope: RuleScope, now: Int64) {
            self.scope = scope
            self.now = now
        }
    }

    func claimImport(on target: DatabaseQueue) throws -> ImportGrant {
        try ImportGrant(scope: scope, now: consume(on: target))
    }

    func consume(on target: DatabaseQueue, stopping: Bool = false) throws -> Int64 {
        try lock.withLock {
            guard state == .ready, queue == ObjectIdentifier(target), .now < deadline, !Task.isCancelled else {
                throw AgentFailure.stale
            }
            state = .consumed
            let time = clock.read()
            guard stopping || time.reliable else { throw AgentFailure.stale }
            return time.seconds
        }
    }

    /// An import can take long enough for the app to lock, a grant to expire,
    /// or the accounting month to change. Roll the entire write back in that case.
    func finish(started: Int64, expires: Int64? = nil) throws {
        let time = clock.read()
        try lock.withLock {
            defer { state = .invalid }
            guard state == .consumed, .now < deadline, !Task.isCancelled else { throw AgentFailure.stale }
            if let expires {
                guard time.reliable, started <= time.seconds, time.seconds < expires,
                    RuleVersion.cycle(at: time.seconds) == RuleVersion.cycle(at: started)
                else { throw AgentFailure.stale }
            }
        }
    }
}

extension LedgerSession {
    func invalidateRules() {
        habits.clear()
        ruleSessionID = UUID()
        rulePermit?.invalidate()
        rulePermit = nil
    }

    func currentRuleScope() throws -> RuleScope {
        guard case .ready(let snapshot) = state, UIApplication.shared.applicationState == .active else {
            throw AgentFailure.stale
        }
        let workspace = try reviewWorkspace(for: snapshot.revision)
        _ = try verifyActionScope(revision: snapshot.revision, binding: workspace.binding)
        return RuleScope(revision: snapshot.revision, binding: workspace.binding, session: ruleSessionID)
    }

    private func withRulePermission(
        _ scope: RuleScope, write: (LedgerStore, RulePermit) async throws -> Void
    ) async throws {
        try Task.checkCancellation()
        guard try currentRuleScope() == scope else { throw AgentFailure.stale }
        try await save { store in
            let ticket = RulePermit(scope, store: store, clock: ruleClock)
            rulePermit = ticket
            defer {
                ticket.invalidate()
                if rulePermit === ticket { rulePermit = nil }
            }
            try await write(store, ticket)
        }
    }

    /// Called only after native confirmation of all fields in this particular preview.
    func enableRule(_ plan: RulePreview) async throws {
        if let suggestion = plan.suggestion { try habits.validate(suggestion, in: self) }
        try await withRulePermission(plan.scope) { store, permit in
            try await store.queue.write { db in
                let now = try permit.consume(on: store.queue)
                try RuleRegistry(db, now: now).enable(plan, in: db)
                try permit.finish(started: now, expires: plan.expires)
            }
        }
    }

    func pauseRule(_ version: RuleVersion, in book: RuleBook) async throws {
        guard book.versions.contains(version) else { throw AgentFailure.stale }
        try await withRulePermission(book.scope) { store, permit in
            try await store.queue.write { db in
                let now = try permit.consume(on: store.queue, stopping: true)
                try RuleRegistry(db, now: now).pause(version.id, binding: permit.scope.binding, in: db)
                try permit.finish(started: now)
            }
        }
    }

    func commitReceipts(_ approval: ReceiptApproval) async throws {
        let plan = try approval.consume()
        guard plan.batch.valid, plan.importCount > 0 else { throw ImportError.stale }
        try await withRulePermission(plan.batch.scope) { store, permit in
            try await store.commitReceipts(plan, permit: permit)
        }
    }

    func commitImport(_ preview: ImportPreview, requestID: UUID = UUID()) async throws {
        guard preview.automaticCount > 0 else {
            try await save { try await $0.commitImport(preview, requestID: requestID) }
            return
        }
        guard let scope = preview.ruleScope else { throw ImportError.stale }
        do {
            try await withRulePermission(scope) { store, permit in
                try await store.commitImport(preview, requestID: requestID, permit: permit)
            }
        } catch is AgentFailure {
            throw ImportError.stale
        }
    }
}
