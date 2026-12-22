import Foundation

/// Compare like with like. Cash includes holds, credit is debt less any surplus.
struct BalanceAccount: Identifiable, Sendable, AccountOpening {
    let id: String
    let name: String
    let kind: AccountKind
    let ledgerFen: Int64
    let heldFen: Int64
    let openingDay: String
    let openingThrough: Int64?

    func difference(observedFen: Int64) throws -> Int64 {
        guard observedFen != .min, kind.isCredit || observedFen >= 0 else { throw LedgerError.invalidAmount }
        let (delta, overflow) = observedFen.subtractingReportingOverflow(ledgerFen)
        guard !overflow, delta != .min else { throw LedgerError.invalidAmount }
        return delta
    }
}

struct BalanceCheck: Identifiable, Sendable {
    let id: String
    let accountID: String
    let checkedAt: Date
    let observedFen: Int64
    let ledgerFen: Int64
    let differenceFen: Int64
    let note: String?
    let adjustmentID: String?
    let adjustedAt: Date?
    let reversedAt: Date?
    /// Recomputed at the original cutoff for the newest observation only.
    /// A later backfill can explain a gap without any balance adjustment.
    let reviewedFen: Int64?

    var isAdjusted: Bool { adjustmentID != nil && reversedAt == nil }
    var needsReview: Bool { reviewedFen.map { $0 != observedFen } ?? false }
    var canAdjust: Bool { adjustmentID == nil && differenceFen != 0 && reviewedFen == ledgerFen }
    var remainingFen: Int64? {
        guard let reviewedFen else { return nil }
        let (delta, overflow) = observedFen.subtractingReportingOverflow(reviewedFen)
        return overflow || delta == .min ? nil : delta
    }
}

extension LedgerSnapshot {
    var balanceAccounts: [BalanceAccount] {
        accounts.map {
            BalanceAccount(
                id: $0.id, name: $0.name, kind: $0.kind, ledgerFen: $0.balanceFen, heldFen: $0.heldFen,
                openingDay: $0.openingDay, openingThrough: $0.openingThrough)
        }
            + creditAccounts.map {
                BalanceAccount(
                    id: $0.id, name: $0.name, kind: $0.kind, ledgerFen: $0.outstandingFen - $0.creditBalanceFen,
                    heldFen: 0, openingDay: $0.openingDay, openingThrough: $0.openingThrough)
            }
    }
}

enum BalanceCheckError: Error, Equatable {
    case stale, alreadyMatched, invalidNote, adjustmentUnavailable
}
