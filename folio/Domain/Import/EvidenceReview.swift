import Foundation

extension ImportEvidence {
    var canRecord: Bool {
        reason != .conflict && conflictsWith == nil && line.kind != .repayment && line.kind != .refund
    }

    func canMatch(_ entry: LedgerEntry) -> Bool {
        guard !entry.isReversed, entry.amountFen == line.amountFen, conflictsWith == nil,
            entry.businessDay == line.day || abs(entry.occurredAt.timeIntervalSince(line.date)) <= 3 * 86400
        else { return false }
        switch line.kind {
        case .refund: guard entry.kind == .refund else { return false }
        case .repayment: guard entry.kind == .repayment else { return false }
        default: break
        }
        switch entry.kind {
        case .expense: return line.direction != .incoming
        case .refund, .income: return line.direction != .outgoing
        case .repayment: return line.direction != .incoming || line.kind == .repayment
        case .transfer: return true
        }
    }

    func canRefund(_ entry: LedgerEntry) -> Bool {
        line.kind == .refund && !entry.isReversed && entry.kind == .expense && entry.businessDay <= line.day
            && entry.amountFen - entry.refundedFen >= line.amountFen
    }
}

extension ImportResolution {
    var fields: [String] {
        switch self {
        case .ignore: ["ignore"]
        case .match(let id): ["match", id]
        case .record(let kind, let account, let category, let bill):
            ["record", kind.rawValue, account, category ?? "", bill?.id ?? ""]
        case .transfer(let from, let to): ["transfer", from, to]
        case .repay(let from, let statement): ["repay", from, statement]
        case .refund(let expense): ["refund", expense]
        }
    }
}
