import Foundation
import GRDB

/// A queue entry only locates a message. To post it we also require the same
/// account revision, mailbox grant, file rules and a fresh foreground permit.
struct MailPosting: Sendable {
    let item: MailQueueItem
    let delivery: MailboxService.Delivery
    let workspace: AgentWorkspace

    private func checkGrants() throws -> (MailboxTrack, PostingPolicy) {
        let account = delivery.account
        let message = delivery.message
        let journal = try MailSyncJournal.read(in: workspace)
        let rules = try PostingPolicy.read(in: workspace)
        guard item.reason == .queued, delivery.bill.canPostFiles, item.accountID == account.id,
            account.id == message.accountID, message.sender == account.sender, !account.sender.isEmpty,
            item.validity == message.validity, item.uid == message.id,
            item.fingerprint == MailQueueItem.digest(message),
            let track = journal.tracks[account.id], track.enabled, track.permission == item.permission,
            track.pending.contains(item), item.policy == rules.version, item.received > track.granted,
            let sent = message.date?.timeIntervalSince1970, sent > Double(track.granted), sent <= Double(item.received),
            delivery.bill.documents.allSatisfy({ track.sources.contains($0.source) }),
            try MailboxService.contains(account, binding: workspace.binding)
        else { throw MailSyncError.stale }
        return (track, rules)
    }

    func commit(_ db: Database, permit: RulePermit, queue: DatabaseQueue) throws {
        let grant = try permit.claimImport(on: queue)
        let (track, policy) = try checkGrants()
        guard grant.scope.binding == workspace.binding, grant.now >= item.received,
            grant.now >= policy.changed, let date = delivery.message.date
        else { throw MailSyncError.stale }

        // SQLite can commit before the local queue is acknowledged. The receipt
        // is intentionally retained on undo so retry cannot resurrect a purchase.
        let recorded = try Bool.fetchOne(
            db,
            sql: """
                SELECT EXISTS(SELECT 1 FROM change_log
                    WHERE entity='import_batches' AND field='mail_delivery' AND new_value=?)
                """, arguments: [item.id.uuidString])
        if recorded == true {
            try permit.finish(started: grant.now)
            return
        }

        let input = try ReconciliationInput(documents: delivery.bill.documents, choices: .init(), scope: grant.scope)
        let accounts = try ImportAccount.choices(LedgerStore.cashAccounts(db), CreditQueries.accounts(db))
        let received = Int64(date.timeIntervalSince1970)
        let rules = policy.rules.filter { rule in
            rule.accepts(received: received, photos: false, now: grant.now)
                && accounts.contains { $0.id == rule.draft.accountID && $0.name == rule.accountName }
        }
        var usage = try PostingHistory(db, now: grant.now)
        guard grant.now >= usage.lastPosting else { throw MailSyncError.stale }
        var expiry = PostingUsage.startOfDay(grant.now) + 86400
        // One transaction for all attachments. A bank row sees earlier wallet
        // postings immediately. Ambiguous links still require a human decision.
        for document in input.statements {
            try Task.checkCancellation()
            let applicable = rules.filter { $0.draft.provider == document.source }
            guard !applicable.isEmpty else { throw MailSyncError.stale }
            let limits = ReceiptLimits(
                accounts: Set(applicable.map(\.draft.accountID)), singleFen: .max, totalFen: .max)
            let preview = try document.inboxPreview(db, limits: limits, scope: grant.scope, now: grant.now)
            guard preview.importCount > 0 else { continue }
            if let end = applicable.compactMap(\.expires).min() { expiry = min(expiry, end) }
            let plan = try StandingPlan(
                db, preview: preview, rules: applicable, received: received, grant: grant, usage: &usage,
                authorizedAfter: track.granted)
            let result = try LedgerStore.writeImport(
                db, preview: plan.preview, requestID: UUID(), grant: plan.preview.automaticCount == 0 ? nil : grant,
                postingTime: grant.now)
            if let end = result.expires { expiry = min(expiry, end) }
            try plan.audit(db, batch: result.batch, fingerprints: [:], received: received)
            try result.batch.log(
                db, entity: "import_batches", key: result.batch.id, field: "mail_delivery", new: item.id.uuidString)
        }
        _ = try checkGrants()
        try permit.finish(started: grant.now, expires: expiry)
    }
}

extension LedgerSession {
    func postMail(_ delivery: MailboxService.Delivery, item: MailQueueItem) async throws {
        let scope = try currentRuleScope()
        let workspace = try reviewWorkspace(for: scope.revision)
        guard acceptsShares, delivery.bill.canPostFiles else { throw MailSyncError.stale }
        let posting = MailPosting(item: item, delivery: delivery, workspace: workspace)
        try await withRulePermission(scope) { store, permit in
            postingPermit = permit
            defer { if postingPermit === permit { postingPermit = nil } }
            try await store.queue.write { db in
                try posting.commit(db, permit: permit, queue: store.queue)
            }
        }
    }
}
