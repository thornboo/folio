import Foundation

/// A nil field is untouched. An empty category or project explicitly removes it.
struct BatchCorrection: Equatable, Codable, Sendable {
    var categoryID: String?
    var projectID: String?
    var merchant: String?
    var accountID: String?

    var fields: [String] {
        [
            categoryID == nil ? nil : "分类", projectID == nil ? nil : "项目",
            merchant == nil ? nil : "商户", accountID == nil ? nil : "付款账户",
        ].compactMap { $0 }
    }

    static func categories(in snapshot: LedgerSnapshot) -> [LedgerCategory] {
        let paths = Set(snapshot.expenseCategories.map(\.path))
        return snapshot.expenseCategories
            + EntryKind.expense.categories.filter { !paths.contains($0) }
            .map(BudgetScope.preset)
    }

    func preview(in snapshot: LedgerSnapshot, entryIDs: Set<String>, requestID: UUID = UUID()) throws
        -> BatchCorrectionPreview
    {
        guard !entryIDs.isEmpty, !fields.isEmpty else { throw BatchCorrectionError.empty }
        let category = Self.categories(in: snapshot).first { $0.id == categoryID }
        let project = snapshot.projects.first { $0.id == projectID }
        let account = snapshot.accounts.first { $0.id == accountID }
        guard categoryID == nil || categoryID == "" || category != nil,
            projectID == nil || projectID == "" || project != nil, accountID == nil || account != nil
        else { throw BatchCorrectionError.stale }
        if let merchant {
            guard !merchant.isEmpty, merchant == merchant.trimmingCharacters(in: .whitespacesAndNewlines),
                merchant.count <= 80, !merchant.contains("\0")
            else { throw BatchCorrectionError.merchant }
        }
        let chosen = snapshot.entries.filter { entryIDs.contains($0.id) }
        guard chosen.count == entryIDs.count else { throw BatchCorrectionError.stale }
        let index = BatchCorrectionIndex(snapshot)
        var rows: [BatchCorrectionState] = []
        var debit: Int64 = 0
        for entry in chosen {
            let row = try index.state(entry)
            let moving = accountID != nil && accountID != row.accountID
            if moving, let account {
                try index.checkMove(entry, to: account, in: snapshot)
                debit = try sumFen(debit, entry.amountFen)
            }
            guard
                moving || (categoryID != nil && categoryID != (row.categoryID ?? ""))
                    || (projectID != nil && projectID != (row.projectID ?? ""))
                    || (merchant != nil && merchant != row.merchant)
            else { continue }
            rows.append(row)
        }
        guard !rows.isEmpty else { throw BatchCorrectionError.empty }
        if debit > 0, let account {
            try Self.checkFunds(account, amount: debit, in: snapshot)
        }
        return BatchCorrectionPreview(
            id: requestID, change: self, rows: rows, categoryName: category?.path,
            projectName: project?.name, accountName: account?.name)
    }

    static func checkFunds(_ account: LedgerAccount, amount: Int64, in snapshot: LedgerSnapshot) throws {
        guard account.availableToPayFen - snapshot.savings.reservedFen(in: account.id) >= amount
        else { throw BatchCorrectionError.funds }
    }
}

struct BatchCorrectionPreview: Identifiable, Equatable, Codable, Sendable {
    let id: UUID
    let change: BatchCorrection
    let rows: [BatchCorrectionState]
    let categoryName: String?
    let projectName: String?
    let accountName: String?

    func differences(_ row: BatchCorrectionState) -> [String] {
        var result: [String] = []
        if change.categoryID != nil, change.categoryID != (row.categoryID ?? "") {
            result.append("分类  \(row.categoryName ?? "未分类") → \(categoryName ?? "未分类")")
        }
        if change.projectID != nil, change.projectID != (row.projectID ?? "") {
            result.append("项目  \(row.projectName ?? "无") → \(projectName ?? "无")")
        }
        if let name = change.merchant, name != row.merchant {
            result.append("商户  \(row.merchant ?? "未指定") → \(name)")
        }
        if let accountName, change.accountID != row.accountID {
            result.append("付款账户  \(row.accountName) → \(accountName)")
        }
        return result
    }
}

struct BatchCorrectionReceipt: Identifiable, Sendable {
    let id: String
    let createdAt: Date
    let count: Int
    let summary: String
    let undone: Bool
}

/// Persist the annotation owner and absence of a detail row, as well as its visible values.
struct BatchCorrectionState: Identifiable, Equatable, Codable, Sendable {
    let id: String
    let postingID: String
    let day: String
    let amount: Int64
    let accountID: String
    let accountName: String
    let categoryID: String?
    let categoryName: String?
    let projectID: String?
    let projectName: String?
    let operationID: String?
    let locked: Bool
    let merchant: String?
    let links: [String]
}

struct BatchCorrectionIndex {
    private let projects: [String: String]
    private let links: [String: [ImportEvidence]]
    private let disputed: Set<String>

    init(_ snapshot: LedgerSnapshot) {
        projects = Dictionary(uniqueKeysWithValues: snapshot.projects.map { ($0.id, $0.name) })
        links = snapshot.imports.linked
        disputed = Set(snapshot.imports.pending.compactMap(\.conflictsWith))
    }

    func state(_ entry: LedgerEntry) throws -> BatchCorrectionState {
        let sources = links[entry.id] ?? []
        guard entry.kind == .expense, !entry.isReversed, !entry.hasExpenseArrangement,
            entry.canFullEdit(sources: [], allowLegacyMetadata: true), let detail = entry.classification,
            !detail.archived, !detail.agentAssigned,
            detail.projectID.map({ projects[$0] != nil }) ?? true,
            sources.allSatisfy({ $0.state == "accepted" && !$0.undone && !disputed.contains($0.id) })
        else { throw BatchCorrectionError.protected }
        return BatchCorrectionState(
            id: entry.id, postingID: detail.postingID, day: entry.businessDay, amount: entry.amountFen,
            accountID: entry.draft.accountID, accountName: entry.accountName, categoryID: detail.categoryID,
            categoryName: entry.category, projectID: detail.projectID,
            projectName: detail.projectID.flatMap { projects[$0] },
            operationID: detail.operationID, locked: detail.locked, merchant: entry.canonicalMerchant,
            links: sources.map { $0.linkID ?? $0.id }.sorted())
    }

    func checkMove(_ entry: LedgerEntry, to target: LedgerAccount, in snapshot: LedgerSnapshot) throws {
        guard !entry.historical, !entry.hasSourceHistory, (links[entry.id] ?? []).isEmpty,
            entry.businessDay == BusinessDay.local(entry.occurredAt),
            let original = snapshot.accounts.first(where: { $0.id == entry.draft.accountID }),
            !target.includesInOpening(entry.occurredAt),
            !snapshot.balanceChecks.contains(where: {
                ($0.accountID == original.id || $0.accountID == target.id) && $0.checkedAt >= entry.occurredAt
            })
        else { throw BatchCorrectionError.account }
    }
}

enum BatchCorrectionError: LocalizedError, Equatable {
    case empty, protected, stale, account, funds, merchant

    var errorDescription: String? {
        switch self {
        case .empty: "请选取支出并指定要修改的内容，已相同的项目会自动略过。"
        case .protected: "所选支出已有撤销、退款、关联计划、自动分类或待确认事项，请单独核对。"
        case .stale: "账单或修正记录已变化，请重新核对。整批均未修改。"
        case .account: "只能在已开账的现金账户之间更换手工支出的付款账户。导入、跨日或已经核对余额的记录请单独处理。"
        case .funds: "扣除冻结和储蓄预留后，付款账户可用余额不足。"
        case .merchant: "请填写 1 至 80 个字的商户名称。"
        }
    }
}
