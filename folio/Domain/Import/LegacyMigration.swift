import Foundation

struct LegacyOptions: Equatable, Sendable {
    enum Choice: Equatable, Sendable {
        case skip, separate
        case link(String)
    }
    /// An empty key means the export supplied no account. An empty value
    /// deliberately clears a suggestion, including a suggested category.
    var accounts: [String: String] = [:]
    var sourceOverrides: [Int: String] = [:]
    var destinationOverrides: [Int: String] = [:]
    var categories: [LegacyCategoryKey: String] = [:]
    var choices: [Int: Choice] = [:]
    var times: [Int: Date] = [:]
    var includeNotes = true
    var booksAsProjects = false
    var historyOnly = false
}

struct LegacyItem: Identifiable, Sendable, Equatable {
    enum Decision: Equatable, Sendable {
        case add
        case link(String)
        case duplicate(String)
        case review(String)
        case skip
    }

    let row: LegacyRow
    let fingerprint: String
    let sourceKey: String?
    let occurrence: Int
    let date: Date
    let accountID: String?
    let destinationID: String?
    let category: String?
    let project: String?
    var historical = false
    var candidates: [String] = []
    var canSeparate = false
    var decision: Decision = .add
    var id: Int { row.row }
    var needsReview: Bool {
        if case .review = decision { return true }
        return false
    }
    var willSave: Bool {
        switch decision {
        case .add, .link: true
        default: false
        }
    }
}

struct LegacyBalance: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let credit: Bool
    let beforeFen: Int64
    var afterFen: Int64
}

struct LegacyTotals: Equatable, Sendable {
    var added = 0
    var historical = 0
    var matched = 0
    var duplicates = 0
    var skipped = 0
    var pending = 0
    var expenseFen: Int64 = 0
    var incomeFen: Int64 = 0
    var transferFen: Int64 = 0
    var cashBeforeFen: Int64 = 0
    var cashAfterFen: Int64 = 0
    var total: Int { added + matched + duplicates + skipped + pending }
}

struct LegacyPreview: Identifiable, Sendable {
    let id: UUID
    let document: LegacyExport
    let options: LegacyOptions
    let accounts: [String: String]
    let items: [LegacyItem]
    let totals: LegacyTotals
    let balances: [LegacyBalance]
    var canSave: Bool { totals.pending == 0 && totals.added + totals.matched > 0 }
}

/// Original labels remain attached to evidence even when reporting uses
/// different categories. No original export, attachments or access tokens.
struct LegacyOrigin: Equatable, Sendable {
    let batchID: String
    let provider: LegacyProvider
    let sourceRow: Int
    let fingerprint: String
    let sourceKey: String?
    let occurrence: Int
    let book: String?
    let account: String?
    let category: String?
    let merchant: String?
    let memo: String?
    let project: String?
    let tags: [String]
    let dateOnly: Bool
    let seconds: Int64
    let created: Bool
}

struct LegacyBatch: Identifiable, Sendable {
    let id: String
    let provider: LegacyProvider
    let createdAt: Date
    let totals: LegacyTotals
    let balances: [LegacyBalance]
    let undone: Bool
    let retained: Int
}

enum LegacyMigrationError: LocalizedError, Equatable {
    case invalid, missingAccount, unresolved, stale, verification, duplicateTarget, creditLimit
    var errorDescription: String? {
        switch self {
        case .invalid: "无法核对文件中的日期、金额或行号，请检查原表。"
        case .missingAccount: "请先添加收付款账户，并确认余额已包含哪些交易。"
        case .unresolved: "请处理待核对的记录，或明确选择本次跳过。"
        case .stale: "账本或映射已变化，请重新预览。"
        case .verification: "迁移前后的收支或账户余额未能核对一致。已取消本次写入。"
        case .duplicateTarget: "有多行同时关联同一笔流水，请重新核对。"
        case .creditLimit: "迁移后将超出信用账户可用额度，请检查期初欠款或付款账户。"
        }
    }
}
