import Foundation

/// A grant lasts for one selection only. Limits apply to gross new expenses,
/// across providers and accounts. Credits never replenish the allowance.
struct ReceiptLimits: Equatable, Sendable {
    let accounts: Set<String>
    let singleFen: Int64
    let totalFen: Int64

    var valid: Bool { !accounts.isEmpty && singleFen > 0 && totalFen >= singleFen }
}

struct ReceiptDraft: Sendable, Identifiable {
    let id: Int
    let fingerprint: String
    let evidence: ReceiptEvidence
    let inspected: Bool
    var reading: ReceiptReading
    var accountID: String?
    var category: String?
    var skipped = false
    var deferred = false

    init(row: Int, image: ReceiptImage, reading: ReceiptReading) {
        id = row
        fingerprint = image.fingerprint
        inspected = image.inspected
        evidence = ReceiptEvidence(text: image.text)
        self.reading = reading
    }

    var verified: Bool { inspected && evidence.verifiesExpense(reading) }

    func line(scope: String) throws -> StatementLine {
        let row = reading
        guard row.amountFen > 0, row.amountFen <= 999_999_999_999, row.date.timeIntervalSince1970.isFinite,
            (0...253_402_300_799).contains(row.date.timeIntervalSince1970),
            row.merchant == StatementValues.display(row.merchant), row.method == StatementValues.display(row.method)
        else { throw ImportError.invalidChoice }
        let direction: StatementLine.Direction?
        let reason: ImportReason?
        switch row.event {
        case .expense: (direction, reason) = (.outgoing, nil)
        case .income: (direction, reason) = (.incoming, nil)
        case .transfer: (direction, reason) = (nil, .transfer)
        case .repayment: (direction, reason) = (.outgoing, .repayment)
        case .refund: (direction, reason) = (.incoming, .refund)
        case .unknown: (direction, reason) = (nil, .unclearFlow)
        }
        let status = row.status == .success ? reason : reason ?? .unclearStatus
        let external = evidence.externalID(for: row)
        let reference = external ?? "image-" + fingerprint
        let key = StatementValues.eventID(
            source: row.source, scope: scope, kind: row.kind, reference: reference, direction: direction,
            fen: row.amountFen, date: row.date, dayOnly: row.dayOnly, merchant: row.merchant, method: row.method,
            reason: status)
        // RuleImport can supersede a hint but cannot override a user's explicit choice.
        let allowed = row.kind.ordinary?.categories ?? []
        let hint =
            StatementValues.suggestedCategory(for: row.kind, text: row.merchant)
            ?? row.category.flatMap { allowed.contains($0) ? $0 : nil }
        return StatementLine(
            id: key, row: id, kind: row.kind, direction: direction, amountFen: row.amountFen, date: row.date,
            dateOnly: row.dayOnly, merchant: cleaned(row.merchant) ?? row.source.name,
            method: cleaned(row.method) ?? "未注明方式", category: hint, externalID: external, reason: status,
            identifiedMerchant: inspected && evidence.verifiesMerchant(row))
    }
}

/// Proposals for all providers are calculated before the first write. An image
/// cannot be counted twice even when a second extraction gave different fields.
struct ReceiptBatch: Sendable {
    let scope: RuleScope
    let accountScope: String
    let rows: [ReceiptDraft]
    let limits: ReceiptLimits?
    let expires: ContinuousClock.Instant

    var valid: Bool {
        guard (1...ReceiptPreview.maximumCount).contains(rows.count),
            Set(rows.map(\.id)).count == rows.count,
            rows.allSatisfy({ (1...ReceiptPreview.maximumCount).contains($0.id) && $0.fingerprint.utf8.count == 64 }),
            .now < expires
        else { return false }
        guard let limits else { return true }
        return limits.valid
            && rows.allSatisfy {
                $0.accountID == nil && $0.category == nil && !$0.deferred && !$0.skipped
            }
    }
}

struct ReceiptPlan: Sendable, Identifiable {
    let id = UUID()
    let batch: ReceiptBatch
    let groups: [ImportPreview]
    let repeated: Set<Int>

    var items: [ImportProposal] { groups.flatMap(\.items).sorted { $0.id < $1.id } }
    var importCount: Int { groups.reduce(0) { $0 + $1.importCount } }
    var newCount: Int { groups.reduce(0) { $0 + $1.newCount } }
    var pendingCount: Int { groups.reduce(0) { $0 + $1.reviewCount } }
    var matches: Int { groups.reduce(0) { $0 + $1.matchedCount } }
    var duplicates: Int { groups.reduce(repeated.count) { $0 + $1.duplicates } }
    // At most eight validated amounts, each below 10^12 fen.
    var expenseFen: Int64 { groups.reduce(0) { $0 + $1.expenseFen } }
    var incomeFen: Int64 { groups.reduce(0) { $0 + $1.incomeFen } }

    func notice(row: Int) -> ImportRuleNotice? {
        groups.lazy.compactMap { $0.ruleNotices[row] }.first
    }

    func equivalent(to other: ReceiptPlan) -> Bool {
        repeated == other.repeated && groups.count == other.groups.count
            && zip(groups, other.groups).allSatisfy {
                $0.items == $1.items && $0.accounts == $1.accounts && $0.ruleNotices == $1.ruleNotices
                    && $0.document.source == $1.document.source && $0.options == $1.options
            }
    }
}
