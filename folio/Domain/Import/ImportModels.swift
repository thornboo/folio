import Foundation

struct ImportOptions: Equatable, Sendable {
    // Missing means "suggest". An empty ID explicitly clears a suggestion.
    var accounts: [String: String] = [:]
    // A receipt batch can contain two similarly labelled cards. A correction
    // to one image must not silently change the rest of the batch.
    var rowAccounts: [Int: String] = [:]
    var reviewReasons: [Int: ImportReason] = [:]
    var categories: [Int: String] = [:]
    var deferred: Set<Int> = []
    var excluded: Set<Int> = []
    var reviewAll = false
    var includeHistory = false
}

struct ImportProposal: Identifiable, Equatable, Sendable {
    enum Decision: Equatable, Sendable {
        case post
        case match(String)
        case review(ImportReason)
        case duplicate, excluded
    }
    let line: StatementLine
    let accountID: String?
    let category: String?
    var decision: Decision
    let conflictsWith: String?
    var historical = false
    var settlesNotice = false
    var id: Int { line.row }

    var needsReview: Bool {
        if case .review = decision { return true }
        return false
    }
    var isMatch: Bool {
        if case .match = decision { return true }
        return false
    }
}

struct ImportPreview: Identifiable, Sendable {
    let id = UUID()
    let document: StatementDocument
    let options: ImportOptions
    let accounts: [String: String]
    let items: [ImportProposal]
    let expenseFen: Int64
    let incomeFen: Int64
    var ruleScope: RuleScope?
    var ruleNotices: [Int: ImportRuleNotice] = [:]

    var automaticCount: Int { ruleNotices.values.count { $0.applies } }

    var newCount: Int { items.count { $0.decision == .post } }
    var historyCount: Int { items.count { $0.historical && $0.decision == .post } }
    var matchedCount: Int { items.count { $0.isMatch } }
    var reviewCount: Int { items.count { $0.needsReview } }
    var duplicates: Int { items.count { $0.decision == .duplicate } }
    var skipped: Int { document.skipped.count + items.count { $0.decision == .excluded } }
    var importCount: Int { newCount + matchedCount + reviewCount }
}

struct ImportEvidence: Identifiable, Sendable {
    let batchID: String
    let source: StatementSource
    let scope: String
    let line: StatementLine
    let accountID: String?
    let reason: ImportReason?
    let conflictsWith: String?
    let acceptedVersionFen: Int64?
    let linkID: String?
    let transactionID: String?
    let createdEntry: Bool
    let hasActiveEntry: Bool
    let state: String
    let undone: Bool
    var notice: NoticeReceipt?
    var noticeTargetID: String?
    var settlesNotice = false

    var id: String { line.id }
    var isPending: Bool { !undone && (state == "pending" || state == "conflict") }
}

struct StandingExpense: Identifiable, Sendable {
    let id: String
    let merchant: String
    let account: String
    let amountFen: Int64
}

struct ImportBatch: Identifiable, Sendable {
    let id: String
    let source: StatementSource
    let createdAt: Date
    let undone: Bool
    let added: Int
    let matched: Int
    let pending: Int
    let ignored: Int
    let duplicate: Int
    let skipped: Int
    let retained: Int
    var fromImages = false
    var authorizedImages = false
    var standing: [StandingExpense]? = nil
    var reconciliationID: String? = nil
    var fromMailbox = false
    var fromNotices = false
}

struct ImportInbox: Sendable {
    let pending: [ImportEvidence]
    let batches: [ImportBatch]
    let linked: [String: [ImportEvidence]]
    var retiredNotices: [ImportEvidence] = []

    /// Based on import time and the original posting decision. Later manual
    /// resolutions of pending items are not counted as automatic.
    func postedToday(at now: Date = Date()) -> (count: Int, amount: Int64)? {
        let start = PostingUsage.startOfDay(Int64(now.timeIntervalSince1970))
        var count = 0
        var amount: Int64 = 0
        for batch in batches where !batch.undone && batch.standing != nil {
            let seconds = Int64(batch.createdAt.timeIntervalSince1970)
            guard seconds >= start && seconds < start + 86400 else { continue }
            for expense in batch.standing ?? [] {
                guard let total = try? sumFen(amount, expense.amountFen) else { return nil }
                count += 1
                amount = total
            }
        }
        return count == 0 ? nil : (count, amount)
    }
}

struct ImportAccount: Identifiable, Sendable {
    let id: String
    let name: String
    let kind: AccountKind
    let openingDay: String
    let availableCredit: Int64?

    func matches(method: String) -> Bool {
        name == method || (method == "花呗" && kind == .payLater)
    }

    static func choices(_ cash: [LedgerAccount], _ cards: [CreditAccount]) -> [Self] {
        cash.map { Self(id: $0.id, name: $0.name, kind: $0.kind, openingDay: $0.openingDay, availableCredit: nil) }
            + cards.map {
                Self(
                    id: $0.id, name: $0.name, kind: $0.kind, openingDay: $0.openingDay, availableCredit: $0.availableFen
                )
            }
    }
}

enum ImportResolution: Sendable, Equatable {
    case ignore
    case match(String)
    case record(EntryKind, account: String, category: String?, bill: PlannedBill? = nil, historical: Bool = false)
    case transfer(from: String, to: String)
    case repay(from: String, statement: String)
    case refund(expense: String)
}
