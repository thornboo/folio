import Foundation

/// Work done on imports during one Beijing day. A payment may have happened
/// much earlier. Today's actual spending comes from LedgerSnapshot separately.
struct BookkeepingReport: Sendable {
    let automatic: [StandingExpense]
    let automaticFen: Int64?
    let manualCount: Int
    let linkedCount: Int
    let settledCount: Int
    let duplicates: Int
    let skipped: Int
    let processedCount: Int

    var automaticCount: Int { automatic.count }
    var hasActivity: Bool {
        automaticCount > 0 || manualCount > 0 || linkedCount > 0 || duplicates > 0 || skipped > 0
    }

    init(snapshot: LedgerSnapshot, now: Date = .now) {
        self.init(inbox: snapshot.imports, now: now)
    }

    init(inbox: ImportInbox, now: Date) {
        let start = PostingUsage.startOfDay(Int64(now.timeIntervalSince1970))
        let day = start..<(start + 86400)
        var posted = [StandingExpense]()
        var originalOwners = Set<String>()
        var processed = Set<String>()
        var repeated = 0
        var omitted = 0
        for batch in inbox.batches where !batch.undone {
            let today = day.contains(Int64(batch.createdAt.timeIntervalSince1970))
            if today {
                repeated += batch.duplicate
                omitted += batch.skipped
            }
            for expense in batch.standing ?? [] where !expense.reversed {
                if let id = expense.transactionID {
                    guard originalOwners.insert(id).inserted else { continue }
                    if today { processed.insert(id) }
                }
                if today { posted.append(expense) }
            }
        }

        // Multiple receipts can support one transaction. Settlement is a
        // subset of links and neither is a new charge. Pending items use the
        // time they were resolved, even if the original batch is much older.
        var confirmed = 0
        var linked = 0
        var settled = 0
        for (id, evidence) in inbox.linked {
            var created = false
            var matched = false
            var verified = false
            for item in evidence where !item.undone && item.state == "accepted" {
                guard let time = item.linkedAt, day.contains(Int64(time.timeIntervalSince1970)) else { continue }
                if item.createdOnLink {
                    if !originalOwners.contains(id) { created = true }
                } else {
                    matched = true
                    if item.settlesNotice { verified = true }
                }
            }
            if created { confirmed += 1 }
            if matched { linked += 1 }
            if verified { settled += 1 }
            if created || matched { processed.insert(id) }
        }
        automatic = posted
        automaticFen = try? posted.reduce(Int64(0)) { try sumFen($0, $1.amountFen) }
        manualCount = confirmed
        linkedCount = linked
        settledCount = settled
        duplicates = repeated
        skipped = omitted
        processedCount = processed.count
    }
}
