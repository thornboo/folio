import Foundation

/// Versioned digest of the evidence used for matching. An unrelated UI preference
/// does not invalidate a review. A new bank receipt can invalidate a refund hint.
struct AgentReviewKey: Sendable {
    private let candidates: String

    init(_ snapshot: LedgerSnapshot) throws {
        guard !snapshot.imports.pending.isEmpty else {
            candidates = ""
            return
        }
        var fields = snapshot.accounts.map(\.id).sorted()
        fields += snapshot.imports.pending.map(Self.event)
        for entry in snapshot.entries where !entry.isReversed {
            try Task.checkCancellation()
            let links = snapshot.imports.linked[entry.id] ?? []
            fields.append(
                StatementValues.digest(
                    [
                        entry.id, entry.kind.rawValue, entry.draft.accountID, String(entry.amountFen),
                        String(entry.refundedFen), String(entry.historical), entry.businessDay,
                        String(entry.occurredAt.timeIntervalSince1970),
                    ] + links.map(Self.event)))
        }
        candidates = StatementValues.digest(fields)
    }

    func fingerprint(_ batch: AgentBatch) -> String {
        let info = batch.batch
        return StatementValues.digest(
            [
                "review-v2", info.id, String(info.added), String(info.matched), String(info.ignored),
                String(info.duplicate), String(info.skipped), batch.events.isEmpty ? "" : candidates,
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
