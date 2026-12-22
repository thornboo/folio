import Foundation
import Observation
import UIKit

/// The system and foreground use the same durable queue. A background wake
/// can discover headers, but never obtains a foreground posting permit.
@MainActor @Observable
final class MailSync {
    private var journal: MailSyncJournal?
    private var worker: Task<Bool, Never>?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var background = false
    private(set) var backgroundUnavailable = false
    private(set) var issue: String?

    var running: Bool { worker != nil }
    var warning: String? {
        if let issue { return issue }
        guard journal?.tracks.values.contains(where: { $0.enabled && $0.issue != nil }) == true else { return nil }
        return "部分邮箱需要检查，请打开「从邮箱查找」查看原因。"
    }
    var pending: [MailQueueItem] {
        (journal?.tracks.values.flatMap(\.pending) ?? []).sorted {
            $0.received == $1.received ? $0.uid > $1.uid : $0.received > $1.received
        }
    }

    func track(_ account: MailboxAccount) -> MailboxTrack { journal?.tracks[account.id] ?? MailboxTrack() }

    func restore(_ workspace: AgentWorkspace, in ledger: LedgerSession) {
        do {
            journal = try MailSyncJournal.read(in: workspace)
            issue = nil
            schedule(in: ledger)
        } catch {
            journal = nil
            issue = MailSyncError.storage.errorDescription
        }
    }

    private func schedule(in ledger: LedgerSession) {
        guard ledger === LedgerSession.live else { return }
        if journal?.enabled == true {
            backgroundUnavailable = !MailRefresh.schedule()
        } else {
            backgroundUnavailable = false
            MailRefresh.cancel()
        }
    }

    func cancel() {
        generation = UUID()
        worker?.cancel()
        worker = nil
    }

    func clear(retire: Bool = false) {
        cancel()
        if retire { MailRefresh.cancel() }
        journal = nil
        issue = nil
    }

    private func location(in ledger: LedgerSession) throws -> AgentWorkspace {
        guard ledger.acceptsShares, case .ready(let snapshot) = ledger.state else { throw MailSyncError.stale }
        return try ledger.reviewWorkspace(for: snapshot.revision)
    }

    private func store(_ next: MailSyncJournal, in workspace: AgentWorkspace) throws {
        try Task.checkCancellation()
        try next.write(in: workspace)
        journal = next
        issue = nil
    }

    func configure(
        _ account: MailboxAccount, enabled: Bool, sources: Set<StatementSource>, in ledger: LedgerSession
    ) throws {
        guard !enabled || !account.sender.isEmpty else { throw MailSyncError.sender }
        let prior = track(account)
        let reducing = prior.enabled && (!enabled || sources.isSubset(of: prior.sources))
        let workspace: AgentWorkspace
        if reducing, let binding = journal?.binding {
            workspace = try ledger.postingWorkspaceToStop(binding: binding)
        } else {
            _ = try ledger.currentRuleScope()
            workspace = try location(in: ledger)
        }
        var next = try MailSyncJournal.read(in: workspace)
        guard try MailboxService.contains(account, binding: workspace.binding) else { throw MailSyncError.stale }
        let time = ledger.ruleClock.read()
        guard reducing || (time.reliable && time.seconds >= prior.granted && time.seconds > 0) else {
            throw MailSyncError.stale
        }
        cancel()
        var value = next.tracks[account.id] ?? MailboxTrack()
        value.enabled = enabled
        value.sources = enabled ? sources : []
        value.permission = UUID()
        value.granted = max(time.seconds, prior.granted)
        value.issue = nil
        // Revocation is immediate, even for work discovered by a previous wake.
        for index in value.pending.indices where value.pending[index].reason == .queued {
            value.pending[index].reason = .permission
        }
        next.tracks[account.id] = value
        try store(next, in: workspace)
        schedule(in: ledger)
        if enabled { start(in: ledger, force: account.id) }
    }

    func prune(to accounts: [MailboxAccount], in ledger: LedgerSession) throws {
        let workspace = try location(in: ledger)
        var next = try MailSyncJournal.read(in: workspace)
        let ids = Set(accounts.map(\.id))
        if !Set(next.tracks.keys).isSubset(of: ids) {
            next.tracks = next.tracks.filter { ids.contains($0.key) }
            try store(next, in: workspace)
            schedule(in: ledger)
        } else {
            journal = next
        }
    }

    func dismiss(_ item: MailQueueItem, in ledger: LedgerSession) throws {
        let workspace = try location(in: ledger)
        var next = try MailSyncJournal.read(in: workspace)
        guard next.tracks[item.accountID]?.pending.contains(item) == true else { throw MailSyncError.stale }
        cancel()
        next.tracks[item.accountID]?.pending.removeAll { $0.id == item.id }
        try store(next, in: workspace)
    }

    func start(in ledger: LedgerSession, force: UUID? = nil) {
        guard journal?.enabled == true, !ledger.saving, UIApplication.shared.applicationState == .active else { return }
        if running && background { cancel() }
        if !running { _ = begin(in: ledger, background: false, force: force) }
    }

    /// Also used by the offline harness. The caller can cancel an expiring BGTask
    /// without ending a later foreground run.
    func refresh(in ledger: LedgerSession, background: Bool, force: UUID? = nil) async -> Bool {
        if !background, !self.background, let worker { return await worker.value }
        guard !Task.isCancelled, !running else { return false }
        let task = begin(in: ledger, background: background, force: force)
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func begin(in ledger: LedgerSession, background: Bool, force: UUID?) -> Task<Bool, Never> {
        self.background = background
        let token = UUID()
        generation = token
        let task = Task {
            defer { if generation == token { worker = nil } }
            do {
                try Task.checkCancellation()
                return try await run(in: ledger, background: background, force: force)
            } catch {
                if !Task.isCancelled, generation == token { issue = MailboxError.message(error) }
                return false
            }
        }
        worker = task
        return task
    }

    private func run(in ledger: LedgerSession, background: Bool, force: UUID?) async throws -> Bool {
        let workspace = try location(in: ledger)
        guard journal?.binding == workspace.binding, journal?.enabled == true else {
            schedule(in: ledger)
            return false
        }
        let service = try ledger.mailboxService()
        let accounts = try await service.accounts()
        try Task.checkCancellation()
        try prune(to: accounts, in: ledger)
        let time = ledger.ruleClock.read()
        guard time.reliable else { throw MailSyncError.stale }
        let today = Date(timeIntervalSince1970: TimeInterval(time.seconds))
        var success = true
        for account in accounts where force == nil || force == account.id {
            try Task.checkCancellation()
            var current = track(account)
            guard current.enabled, !account.sender.isEmpty, time.seconds >= current.granted else { continue }
            let due =
                force != nil || background || current.hasMore
                || (current.lastCheck.map { today.timeIntervalSince($0) >= 900 } ?? true)
            guard due || current.pending.contains(where: { $0.reason == .queued }) else { continue }
            do {
                // Expensive parsing and ledger writes never run in a background refresh.
                if !background {
                    try await drain(account, service: service, in: ledger)
                    current = track(account)
                }
                guard due else { continue }
                let policy = try PostingPolicy.read(in: workspace)
                let page = try await service.page(account, track: current, today: today)
                try Task.checkCancellation()
                try current.enqueue(page, at: time.seconds, policy: policy.version)
                try update(account, current, in: ledger)
                if !background { try await drain(account, service: service, in: ledger) }
            } catch {
                try Task.checkCancellation()
                guard journal?.binding == workspace.binding else { throw MailSyncError.stale }
                success = false
                var failed = track(account)
                failed.issue = MailboxError.message(error)
                try update(account, failed, in: ledger)
            }
        }
        return success
    }

    private func update(_ account: MailboxAccount, _ value: MailboxTrack, in ledger: LedgerSession) throws {
        let workspace = try location(in: ledger)
        guard var next = journal, next.binding == workspace.binding,
            next.tracks[account.id]?.enabled == true
        else { throw MailSyncError.stale }
        next.tracks[account.id] = value
        try store(next, in: workspace)
    }

    private func drain(_ account: MailboxAccount, service: MailboxService, in ledger: LedgerSession) async throws {
        for item in track(account).pending where item.reason == .queued {
            try Task.checkCancellation()
            _ = try ledger.currentRuleScope()
            let result: MailQueueItem?
            do {
                let delivery = try await service.resolve(item)
                try Task.checkCancellation()
                result = try await review(item, delivery, in: ledger)
            } catch MailboxError.stale {
                var changed = item
                changed.reason = .changed
                result = changed
            } catch is MailBillError {
                var failed = item
                failed.reason = .unreadable
                result = failed
            } catch let error as ImportError where error != .stale {
                var failed = item
                failed.reason = .incomplete
                result = failed
            }
            try Task.checkCancellation()
            var next = track(account)
            guard let index = next.pending.firstIndex(of: item) else { throw MailSyncError.stale }
            if let result { next.pending[index] = result } else { next.pending.remove(at: index) }
            try update(account, next, in: ledger)
        }
    }

    private func review(
        _ item: MailQueueItem, _ delivery: MailboxService.Delivery, in ledger: LedgerSession
    ) async throws -> MailQueueItem? {
        let bill = delivery.bill
        var result = item
        if bill.needsAttention || bill.documents.contains(where: \.requiresManualReview) {
            result.reason = bill.parts.contains(where: \.isLocked) ? .locked : .incomplete
        } else if !bill.hasDetails {
            result.reason = bill.parts.contains(where: { $0.summary != nil }) ? .summary : .unreadable
        } else {
            if item.policy != nil && bill.canPostFiles {
                do {
                    try await ledger.postMail(delivery, item: item)
                    return nil
                } catch is MailSyncError {
                    // Permission changed, no matching file rule or a pre-grant statement.
                    // Let the user decide instead of trying again with a broader grant.
                }
            }
            let plan = try await ledger.previewReconciliation(bill.documents)
            if plan.importCount == 0 && plan.duplicates > 0 { return nil }
            result.reason = item.policy == nil ? .review : .permission
            result.details =
                InboxSummary(
                    source: nil, proposed: plan.newCount, pending: plan.pending, linked: plan.matches,
                    duplicates: plan.duplicates, unread: 0
                ).detail
        }
        return result
    }
}

extension LedgerSession {
    func refreshMailInBackground() async -> Bool {
        guard !Task.isCancelled, !appLock.isLocked, UIApplication.shared.isProtectedDataAvailable,
            !preferences.bool(forKey: "maskAmounts")
        else { return false }
        if case .loading = state { await load() }
        guard case .ready = state, !Task.isCancelled else { return false }
        return await mailSync.refresh(in: self, background: true)
    }
}
