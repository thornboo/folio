import Foundation
import Observation

/// The preview freezes the exact selection, ledger, account grants and service.
/// Neither the model nor an old result can create another booking permission.
struct ReceiptRequest: Identifiable {
    let id = UUID()
    let scope: RuleScope
    let images: [ReceiptImage]
    let remote: ReceiptPreview?
    let aliasDigest: String
    let limits: ReceiptLimits?
    let expires: ContinuousClock.Instant
}

@MainActor
final class ReceiptApproval {
    private var plan: ReceiptPlan?

    fileprivate init(_ plan: ReceiptPlan) { self.plan = plan }

    func consume() throws -> ReceiptPlan {
        guard let value = plan, value.batch.valid else { throw ImportError.stale }
        plan = nil
        return value
    }
}

@MainActor @Observable
final class ReceiptSession {
    private(set) var request: ReceiptRequest?
    private(set) var completed = 0
    private(set) var failures: [Int: String] = [:]
    private(set) var plan: ReceiptPlan?
    private(set) var busy = false
    private(set) var saving = false
    private(set) var saved = false
    private(set) var finished = false
    private var owner: UUID?
    private var generation = UUID()

    func clear(in ledger: LedgerSession) {
        generation = UUID()
        ledger.models.discard(owner)
        owner = nil
        request = nil
        plan = nil
        completed = 0
        failures.removeAll()
        busy = false
        saving = false
        saved = false
        finished = false
    }

    func prepare(
        _ images: [ReceiptImage], in ledger: LedgerSession, alias: String = "", remote: Bool,
        limits: ReceiptLimits? = nil
    ) throws {
        guard !busy else { throw RemoteModelError.busy }
        clear(in: ledger)
        let scope = try ledger.currentRuleScope()
        guard (1...ReceiptPreview.maximumCount).contains(images.count),
            Set(images.map(\.fingerprint)).count == images.count, Set(images.map(\.id)).count == images.count,
            images.allSatisfy({ $0.fingerprint.utf8.count == 64 }), case .ready(let snapshot) = ledger.state
        else { throw ImportError.invalidChoice }
        if let limits {
            let accounts = ImportAccount.choices(snapshot.accounts, snapshot.creditAccounts)
            guard limits.valid, limits.accounts.isSubset(of: Set(accounts.map(\.id))) else {
                throw ImportError.invalidChoice
            }
        }
        let target = remote ? try ledger.models.prepareReceipts(in: ledger, images: images) : nil
        owner = target?.id
        request = ReceiptRequest(
            scope: scope, images: images, remote: target, aliasDigest: StatementValues.digest([cleaned(alias) ?? ""]),
            limits: limits, expires: target?.expires ?? .now.advanced(by: .seconds(300)))
    }

    private func check(_ scope: RuleScope, generation token: UUID, in ledger: LedgerSession) throws {
        try Task.checkCancellation()
        guard generation == token, try ledger.currentRuleScope() == scope else { throw ImportError.stale }
        if let owner, !ledger.models.owns(owner, in: ledger) { throw ImportError.stale }
    }

    /// The only call that may use the one-selection automatic grant. Once
    /// consumed, editing or reusing a result always needs a new user action.
    func recognize(_ id: UUID, in ledger: LedgerSession) async throws {
        guard !busy, let item = request, id == item.id else { throw ImportError.stale }
        let token = generation
        request = nil
        busy = true
        defer {
            if generation == token {
                busy = false
                ledger.models.discard(owner)
                owner = nil
            }
        }
        try check(item.scope, generation: token, in: ledger)
        guard .now < item.expires else { throw ImportError.stale }
        var readings: [Result<ReceiptReading, RemoteModelError>] = []
        if let remote = item.remote {
            readings = try await ledger.models.sendReceipts(remote.id, in: ledger) { [weak self] count in
                guard let self, self.generation == token else { return }
                self.completed = count
            }
        } else {
            for image in item.images {
                try Task.checkCancellation()
                if image.inspected, let reading = ReceiptEvidence(text: image.text).localReading {
                    readings.append(.success(reading))
                } else {
                    readings.append(.failure(.invalidReply))
                }
            }
            completed = readings.count
        }
        try check(item.scope, generation: token, in: ledger)
        guard readings.count == item.images.count, .now < item.expires else { throw ImportError.stale }
        var rows: [ReceiptDraft] = []
        for (index, reading) in readings.enumerated() {
            let number = index + 1
            switch reading {
            case .success(let value):
                rows.append(ReceiptDraft(row: number, image: item.images[index], reading: value))
            case .failure(.cancelled):
                failures[number] = "上一张请求中断，这张未发送。"
            case .failure(.invalidReply) where item.remote == nil:
                failures[number] = "本机未读出完整的金额、日期和平台。可换一张清晰凭证或使用 AI 识别。"
            case .failure(.invalidReply):
                failures[number] = "未读出单笔人民币交易，请核对原图。"
            case .failure(let error):
                failures[number] = RemoteModelError.message(for: error)
            }
        }
        if !rows.isEmpty {
            let batch = ReceiptBatch(
                scope: item.scope, accountScope: item.aliasDigest, rows: rows, limits: item.limits,
                expires: item.expires)
            let checked = try await ledger.previewReceipts(batch)
            try check(item.scope, generation: token, in: ledger)
            if item.limits != nil, checked.importCount > 0 {
                try await save(checked, in: ledger, generation: token)
            }
            guard token == generation else { return }
            plan = checked
        }
        finished = true
    }

    func update(_ draft: ReceiptDraft, in ledger: LedgerSession) async throws {
        guard !busy, !saved, let original = plan?.batch, original.limits == nil,
            let index = original.rows.firstIndex(where: { $0.id == draft.id }),
            original.rows[index].fingerprint == draft.fingerprint
        else { throw ImportError.stale }
        var rows = original.rows
        rows[index] = draft
        let changed = ReceiptBatch(
            scope: original.scope, accountScope: original.accountScope, rows: rows, limits: nil,
            expires: original.expires)
        let token = generation
        busy = true
        defer { if token == generation { busy = false } }
        let value = try await ledger.previewReceipts(changed)
        try check(original.scope, generation: token, in: ledger)
        plan = value
    }

    func confirm(_ id: UUID, in ledger: LedgerSession) async throws {
        guard !busy, !saved, let plan, id == plan.id, plan.batch.limits == nil, plan.importCount > 0
        else { throw ImportError.stale }
        let token = generation
        busy = true
        defer { if token == generation { busy = false } }
        try await save(plan, in: ledger, generation: token)
    }

    private func save(_ plan: ReceiptPlan, in ledger: LedgerSession, generation token: UUID) async throws {
        try check(plan.batch.scope, generation: token, in: ledger)
        saving = true
        defer { if token == generation { saving = false } }
        try await ledger.commitReceipts(ReceiptApproval(plan))
        if token == generation { saved = true }
    }
}
