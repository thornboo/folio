import Foundation

/// Fingerprint this batch only. The coordinator rechecks each saved suggestion
/// against current cross-batch evidence before reusing it.
enum AgentReviewKey {
    static func fingerprint(_ batch: AgentBatch) -> String {
        let info = batch.batch
        return StatementValues.digest(
            [
                "review-v3", info.id, String(info.added), String(info.matched), String(info.ignored),
                String(info.duplicate), String(info.skipped),
            ] + batch.events.map(Self.event))
    }

    private static func event(_ item: ImportEvidence) -> String {
        // StatementLine.id already covers the raw provider identity, time, amount and merchant.
        StatementValues.digest([
            item.id, item.batchID, item.accountID ?? "", item.state, item.reason?.rawValue ?? "",
            item.conflictsWith ?? "", item.acceptedVersionFen.map(String.init) ?? "",
            item.transactionID ?? "", String(item.hasActiveEntry), String(item.undone), item.line.day,
        ])
    }
}
