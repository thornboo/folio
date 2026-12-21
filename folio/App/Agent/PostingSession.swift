import Foundation

extension LedgerSession {
    func enablePosting(_ draft: PostingDraft, in book: PostingBook) async throws {
        try Task.checkCancellation()
        let time = ruleClock.read()
        guard acceptsShares, book.trusted, time.reliable, time.seconds >= book.now,
            time.seconds - book.now < 300, try currentRuleScope() == book.scope,
            let account = book.accounts.first(where: { $0.id == draft.accountID }),
            !draft.acceptsNotices || PostingDraft.supportsNotices(provider: draft.provider, account: account.kind),
            draft.merchant.map({ book.familiar.shops(draft.provider, draft.accountID).contains($0) }) ?? true
        else { throw ImportError.stale }
        let workspace = try reviewWorkspace(for: book.scope.revision)
        try book.policy.authorize(draft, account: account.name, now: time.seconds, in: workspace)
        inbox.refresh()
    }

    func pausePosting(_ rule: StandingRule, in book: PostingBook) async throws {
        try stopPosting(rule, in: book)
    }

    func pauseAllPosting(in book: PostingBook) async throws {
        try stopPosting(nil, in: book)
    }

    func setShortcutPosting(_ enabled: Bool, binding: UUID) throws {
        let workspace = try postingWorkspaceToStop(binding: binding)
        let time = ruleClock.read()
        guard !enabled || (!saving && time.reliable) else { throw ImportError.stale }
        let current = try PostingPolicy.read(in: workspace)
        guard (current.shortcutGrant != nil) != enabled else { return }
        if !enabled { postingPermit?.invalidate() }
        try current.setShortcutPosting(enabled, now: time.seconds, in: workspace)
        inbox.refresh()
    }

    /// Revalidate scope after local OCR or file decoding, and again inside
    /// the write transaction. No cached summary is a posting authorization.
    func postShared(_ delivery: StandingDelivery, policy: PostingPolicy) async throws -> [ShareFile] {
        guard acceptsShares else { throw ImportError.stale }
        let scope = try currentRuleScope()
        let workspace = try reviewWorkspace(for: scope.revision)
        guard policy.binding == scope.binding, try PostingPolicy.read(in: workspace) == policy else {
            throw ImportError.stale
        }
        var handled = [ShareFile]()
        do {
            try await withRulePermission(scope) { store, permit in
                postingPermit = permit
                defer { if postingPermit === permit { postingPermit = nil } }
                handled = try await store.queue.write { db in
                    try delivery.commit(db, permit: permit, queue: store.queue, expected: policy, workspace: workspace)
                }
            }
        } catch let replay as StandingDelivery.Replay { return replay.files }
        return handled
    }

    private func stopPosting(_ rule: StandingRule?, in book: PostingBook) throws {
        let workspace = try postingWorkspaceToStop(binding: book.scope.binding)
        let current = try PostingPolicy.read(in: workspace)
        postingPermit?.invalidate()
        try current.pause(rule, now: ruleClock.read().seconds, in: workspace)
        inbox.refresh()
    }
}
