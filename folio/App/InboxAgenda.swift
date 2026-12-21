import Foundation

/// One item represents one decision or one group the user can open. A file
/// preview is not a second set of ledger transactions.
struct InboxAgenda {
    enum Filter: String, CaseIterable {
        case all = "全部"
        case conflicts = "重复与冲突"
        case records = "其他流水"
        case incoming = "待整理"
        case cleanup = "可清理"
    }

    let conflicts: [ImportEvidence]
    let records: [ImportEvidence]
    let shared: [SharedBatch]
    let cleanup: [SharedBatch]
    let mail: Int
    let notices: Int
    let warnings: Bool
    let matching: Bool

    init(
        pending: [ImportEvidence], batches: [SharedBatch] = [], summaries: [String: InboxSummary] = [:],
        mail: Int = 0, notices: Int = 0, warnings: Bool = false, matching: Bool = false
    ) {
        var conflicts = [ImportEvidence]()
        var records = [ImportEvidence]()
        for item in pending {
            if item.requiresComparison { conflicts.append(item) } else { records.append(item) }
        }
        self.conflicts = conflicts
        self.records = records
        self.shared = batches.filter { summaries[$0.id]?.duplicatesOnly != true }
        self.cleanup = batches.filter { summaries[$0.id]?.duplicatesOnly == true }
        self.mail = mail
        self.notices = notices
        self.warnings = warnings
        self.matching = matching
    }

    var incoming: Int { shared.count + mail + notices }
    var count: Int { conflicts.count + records.count + incoming }
    var hasAttention: Bool { count > 0 || warnings }
    var filters: [Filter] { Filter.allCases.filter { $0 == .all || count(for: $0) > 0 } }

    func count(for filter: Filter) -> Int {
        switch filter {
        case .all: count
        case .conflicts: conflicts.count
        case .records: records.count
        case .incoming: incoming
        case .cleanup: cleanup.count
        }
    }

    var summary: String {
        if !conflicts.isEmpty { return "\(conflicts.count) 项可能重复或存在冲突，建议先核对" }
        if warnings { return "部分来源需要检查，请查看收件箱" }
        let labels = [
            (records.count, "笔流水"), (notices, "组通知"), (shared.count, "组截图或文件"), (mail, "封邮件"),
        ].compactMap { count, kind in count > 0 ? "\(count) \(kind)" : nil }
        if !labels.isEmpty { return labels.joined(separator: " · ") }
        if matching { return "正在核对支付通知" }
        if !cleanup.isEmpty { return "\(cleanup.count) 组重复副本可清理" }
        return "当前没有待处理的账单"
    }
}

extension ImportEvidence {
    var requiresComparison: Bool {
        if acceptedVersionFen != nil || conflictsWith != nil || noticeTargetID != nil { return true }
        switch reason {
        case .candidate, .conflict, .noticeConflict, .reversed, .noticeReversed: return true
        default: return false
        }
    }
}

extension LedgerSession {
    func agenda(for snapshot: LedgerSnapshot) -> InboxAgenda {
        guard acceptsShares else { return InboxAgenda(pending: snapshot.imports.pending) }
        return InboxAgenda(
            pending: snapshot.imports.pending, batches: inbox.batches, summaries: inbox.summaries,
            mail: mailSync.pending.count, notices: paymentInbox.matching ? 0 : paymentInbox.pending,
            warnings: inbox.issue != nil || mailSync.warning != nil || paymentInbox.requiresAttention,
            matching: paymentInbox.matching)
    }
}
