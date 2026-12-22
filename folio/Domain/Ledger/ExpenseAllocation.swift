import Foundation

enum ExpensePartKind: String, CaseIterable, Sendable {
    case personal, advance, reimbursement

    var title: String {
        switch self {
        case .personal: "自己承担"
        case .advance: "代付"
        case .reimbursement: "报销"
        }
    }
}

struct ExpenseShareDraft: Sendable, Equatable {
    var kind: ExpensePartKind
    var name: String
    var amountFen: Int64
    var category: LedgerCategory?
    var project: LedgerProject?
    var dueOn: String?
}

struct ExpenseRecovery: Identifiable, Sendable, Equatable {
    let id: String
    let entryID: String
    let amountFen: Int64
    let day: String
    let accountName: String
    let created: Bool
}

struct ExpenseClaim: Identifiable, Sendable, Equatable {
    let id: String
    let kind: ExpensePartKind
    let name: String
    let dueOn: String?
    let amountFen: Int64
    let receivedFen: Int64
    let closedBy: String?
    let recoveries: [ExpenseRecovery]

    var remainingFen: Int64 { closedBy == nil ? amountFen - receivedFen : 0 }
    var absorbedFen: Int64 { closedBy == nil ? 0 : amountFen - receivedFen }
}

struct ExpensePart: Identifiable, Sendable, Equatable {
    let id: String
    let kind: ExpensePartKind
    let name: String
    let amountFen: Int64
    let category: LedgerCategory?
    let parentID: String?
    let parentName: String?
    let project: LedgerProject?
    let dueOn: String?
    let closedBy: String?
    let recoveries: [ExpenseRecovery]
    var receivedFen: Int64 = 0
    var refundedFen: Int64 = 0
    var netFen: Int64 { amountFen - refundedFen }
    var claim: ExpenseClaim? {
        guard kind != .personal else { return nil }
        return .init(
            id: id, kind: kind, name: name, dueOn: dueOn, amountFen: netFen,
            receivedFen: receivedFen, closedBy: closedBy, recoveries: recoveries)
    }

    /// Decide once, at refund time. A later closure or recovery cannot
    /// change how much of a previous refund belonged to each person.
    static func refund(_ amount: Int64, across parts: [ExpensePart]) throws -> [String: Int64] {
        var remaining = amount
        var applied = [String: Int64]()
        for priority in 0...2 {
            for part in parts where part.refundPriority == priority {
                let room = part.netFen - part.receivedFen
                guard room >= 0 else { throw ExpenseError.excess }
                if room > 0 && remaining > 0 {
                    let offset = min(remaining, room)
                    applied[part.id] = offset
                    remaining -= offset
                }
            }
        }
        guard remaining == 0 else { throw ExpenseError.excess }
        return applied
    }

    private var refundPriority: Int {
        if kind == .personal { return 0 }
        return closedBy == nil ? 2 : 1
    }

    static func allocate(_ parts: [ExpensePart], original: LedgerEntry, recorded: [String: Int64]? = nil) throws
        -> [ExpensePart]
    {
        guard original.kind == .expense, !original.isReversed, (1...100).contains(parts.count),
            try parts.reduce(Int64(0), { try sumFen($0, $1.amountFen) }) == original.amountFen
        else { throw ExpenseError.invalidTotal }
        var resolved = parts
        for index in parts.indices {
            let paid = try parts[index].recoveries.reduce(Int64(0)) { try sumFen($0, $1.amountFen) }
            guard paid <= parts[index].amountFen else { throw ExpenseError.excess }
            resolved[index].receivedFen = paid
            resolved[index].refundedFen = 0
        }
        let offsets = try recorded ?? refund(original.refundedFen, across: resolved)
        var total: Int64 = 0
        for index in parts.indices {
            let offset = offsets[parts[index].id] ?? 0
            guard offset >= 0, offset <= parts[index].amountFen - resolved[index].receivedFen else {
                throw ExpenseError.excess
            }
            resolved[index].refundedFen = offset
            total = try sumFen(total, offset)
        }
        guard total == original.refundedFen else { throw ExpenseError.excess }
        return resolved
    }
}

/// A reporting dimension, never a synthetic journal or a second payment.
struct ExpensePortion: Sendable {
    let amountFen: Int64
    let categoryID: String?
    let category: String?
    let parentID: String?
    let parent: String?
    let projectID: String?
    var primary: String { parent ?? category ?? "未分类" }

    func matches(category name: String?) -> Bool {
        name == nil || name == primary || name == category
    }
}

extension LedgerEntry {
    var claims: [ExpenseClaim] { expenseParts.compactMap(\.claim) }
    var isExpenseRecovery: Bool { recoveryID != nil }
    var hasExpenseArrangement: Bool { splitID != nil || mergeID != nil || isExpenseRecovery }
    var hasClaimActivity: Bool { expenseParts.contains { !$0.recoveries.isEmpty || $0.closedBy != nil } }
    var recoverableRefundFen: Int64 {
        guard kind == .expense, !isReversed else { return 0 }
        return amountFen - refundedFen - expenseParts.reduce(0) { $0 + $1.receivedFen }
    }
    var personalFen: Int64 {
        if expenseParts.isEmpty { return amountFen - refundedFen }
        return expenseParts.reduce(0) { total, part in
            total + (part.kind == .personal ? part.netFen : part.claim?.absorbedFen ?? 0)
        }
    }

    var expensePortions: [ExpensePortion] {
        guard expenseFen > 0 else { return [] }
        func original(_ amount: Int64) -> ExpensePortion {
            .init(
                amountFen: amount, categoryID: classification?.categoryID, category: reportingCategory,
                parentID: classification?.parentID, parent: classification?.parentName,
                projectID: classification?.projectID)
        }
        if expenseParts.isEmpty { return [original(expenseFen)] }
        return expenseParts.compactMap { part in
            guard part.kind == .personal else {
                if let claim = part.claim, claim.absorbedFen > 0 { return original(claim.absorbedFen) }
                return nil
            }
            guard part.netFen > 0 else { return nil }
            return ExpensePortion(
                amountFen: part.netFen, categoryID: part.category?.id,
                category: part.category?.path, parentID: part.parentID, parent: part.parentName,
                projectID: part.project?.id)
        }
    }

    func categoryTotals(primary: Bool, matching name: String? = nil) -> [String: Int64] {
        var result: [String: Int64] = [:]
        for part in expensePortions where part.matches(category: name) {
            let title = primary ? part.primary : part.category ?? "未分类"
            result[title, default: 0] += part.amountFen
        }
        return result
    }

    var merchantName: String? { canonicalMerchant ?? legacyOrigins.first(where: \.created)?.merchant ?? cleaned(memo) }
    var canReceiveShare: Bool {
        kind == .income && !isReversed && linkedIncome == nil && !isExpenseRecovery && !fundLinked
    }
}

extension LedgerSnapshot {
    var pendingClaims: [ExpenseClaim] {
        entries.flatMap(\.claims).filter { $0.remainingFen > 0 }
    }

    var outstandingClaimsFen: Int64? {
        try? pendingClaims.reduce(Int64(0)) { try sumFen($0, $1.remainingFen) }
    }
}

enum ExpenseError: LocalizedError, Equatable {
    case invalidTotal, invalidPart, stale, excess, linked, invalidReceipt, hasReceipts, invalidGroup
    case recheckDeposits

    var errorDescription: String? {
        switch self {
        case .invalidTotal: "每项金额必须大于零，所有份额相加须等于原付款金额。"
        case .invalidPart: "请检查分类、项目、代付人或报销单位，到期日不能早于消费日。"
        case .stale: "账单或收款进度已改变，请刷新后再核对。"
        case .recheckDeposits: "同一账户的同额到账流水有变化。请返回后重新核对，已有记录可直接关联。"
        case .excess: "金额超过当前待收或可退款金额，请先核对回款。"
        case .linked: "请先在「拆分与回款」中解除相关安排，再修改或撤销原账单。"
        case .invalidReceipt: "请选消费当日或之后的有效入账流水，金额需与本次回款相同，且尚未关联其他计划。"
        case .hasReceipts: "请先撤销回款或恢复待收，再修改拆分。"
        case .invalidGroup: "请选择 2 至 100 笔尚未合并且未撤销的支出，并填写名称。"
        }
    }
}
