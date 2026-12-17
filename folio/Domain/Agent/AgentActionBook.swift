import Foundation

/// Read-only input for the native selection and confirmation screens. Rebuild
/// inside the write transaction rather than trusting cached findings or UI IDs.
struct AgentActionBook: Sendable {
    let snapshot: LedgerSnapshot
    let binding: UUID
    let taskID: UUID
    let history: [AgentReceipt]
    let recovered: Int
    let review: [AgentChange]
    let expenses: [LedgerEntry]

    private let entries: [String: LedgerEntry]
    private let receipts: [String: AgentReceipt]
    private let events: [String: ImportEvidence]
    private let categories: [String: LedgerCategory]

    init(snapshot: LedgerSnapshot, binding: UUID, taskID: UUID = UUID(), history: [AgentReceipt], recovered: Int = 0) {
        self.snapshot = snapshot
        self.binding = binding
        self.taskID = taskID
        self.history = history
        self.recovered = recovered
        entries = Dictionary(uniqueKeysWithValues: snapshot.entries.map { ($0.id, $0) })
        receipts = Dictionary(uniqueKeysWithValues: history.map { ($0.id, $0) })
        events = Dictionary(uniqueKeysWithValues: snapshot.imports.pending.map { ($0.id, $0) })
        categories = Dictionary(uniqueKeysWithValues: snapshot.expenseCategories.map { ($0.id, $0) })
        let tools = AgentReadTools(snapshot: snapshot)
        review = snapshot.imports.pending.compactMap { item in
            let finding = tools.candidates(for: item)
            guard let target = finding.transactionID else { return nil }
            switch finding.kind {
            case .link: return .link(event: item.id, transaction: target)
            case .refund: return .refund(event: item.id, transaction: target)
            default: return nil
            }
        }
        expenses = snapshot.entries.filter(Self.canClassify)
    }

    private static func canClassify(_ entry: LedgerEntry) -> Bool {
        guard let detail = entry.classification else { return false }
        return entry.kind == .expense && !entry.isReversed && !entry.historical && !detail.locked && !detail.archived
    }

    func original(for receipt: AgentReceipt) -> LedgerEntry? { entries[receipt.transactionID] }

    /// Suggestions only target a unique, existing category. Unknown merchants
    /// stay unselected. The user can always pick a different existing category.
    func suggestion(for entry: LedgerEntry) -> LedgerCategory? {
        let text = entry.memo ?? ""
        let paths: [String]
        if text.contains("面馆") || text.contains("餐厅") {
            paths = ["餐饮 / 正餐", "餐饮"]
        } else if text.contains("咖啡") || text.contains("奶茶") {
            paths = ["餐饮 / 饮品", "餐饮"]
        } else if text.contains("便利店") || text.contains("超市") {
            paths = ["购物 / 日用", "购物"]
        } else if let hint = StatementValues.suggestedCategory(for: .payment, text: text) {
            paths = [hint]
        } else {
            return nil
        }
        for path in paths {
            let matches = snapshot.expenseCategories.filter { $0.path == path }
            guard matches.count <= 1 else { return nil }
            if let category = matches.first {
                return entry.classification?.categoryID == category.id ? nil : category
            }
        }
        return nil
    }

    func difference(for action: AgentChange) throws -> AgentDifference {
        switch action {
        case .classify(let id, let target):
            guard let entry = entries[id], Self.canClassify(entry), let category = categories[target],
                entry.classification?.categoryID != category.id
            else { throw AgentFailure.stale }
            return AgentDifference(
                action: action, kind: .classify, entry: entry, sourceSnapshot: evidence(entry), category: category)
        case .link(let eventID, let id), .refund(let eventID, let id):
            guard review.contains(action), let event = events[eventID], let entry = entries[id] else {
                throw AgentFailure.stale
            }
            return AgentDifference(
                action: action, kind: event.reason == .refund ? .refund : .link, entry: entry,
                sourceSnapshot: evidence(entry), event: event)
        case .undo(let request):
            guard let receipt = receipts[request], !receipt.undone, let entry = original(for: receipt),
                !entry.isReversed
            else { throw AgentFailure.stale }
            return try undoDifference(action, receipt: receipt, entry: entry)
        }
    }

    private func evidence(_ entry: LedgerEntry, excluding link: String? = nil) -> Data {
        let links = (snapshot.imports.linked[entry.id] ?? []).filter { link == nil || $0.linkID != link }
        return AgentDigest.evidence(entry, links: links)
    }

    private func undoDifference(_ action: AgentChange, receipt: AgentReceipt, entry: LedgerEntry) throws
        -> AgentDifference
    {
        var event: ImportEvidence?
        switch receipt.kind {
        case .classify:
            guard let detail = entry.classification, detail.locked == (receipt.rule == nil), !detail.archived,
                detail.postingID == receipt.postingID, detail.categoryID == receipt.categoryID,
                detail.operationID == receipt.id,
                receipt.oldCategoryID.map({ categories[$0] != nil }) ?? true
            else { throw AgentFailure.stale }
            if receipt.rule != nil {
                guard detail.agentAssigned, receipt.oldCategoryID == nil, receipt.amountFen == entry.amountFen,
                    let source = snapshot.imports.linked[entry.id]?.first(where: { $0.id == receipt.eventID }),
                    source.createdEntry, source.hasActiveEntry, source.state == "accepted", !source.undone
                else { throw AgentFailure.stale }
            }
        case .link, .refund:
            let target = receipt.refundID ?? entry.id
            let links = snapshot.imports.linked[target] ?? []
            guard let link = receipt.linkID, let original = links.first(where: { $0.linkID == link }),
                original.id == receipt.eventID, original.line.amountFen == receipt.amountFen,
                original.state == "accepted", !original.undone
            else { throw AgentFailure.stale }
            if receipt.kind == .refund {
                guard let refund = entries[target], !refund.isReversed, refund.kind == .refund,
                    refund.originalExpenseID == entry.id, refund.amountFen == receipt.amountFen,
                    refund.draft.accountID == entry.draft.accountID, links.count == 1, original.createdEntry
                else { throw AgentFailure.stale }
            } else if original.createdEntry {
                throw AgentFailure.stale
            }
            event = original
        }
        let current = evidence(entry, excluding: receipt.kind == .link ? receipt.linkID : nil)
        guard current == receipt.sourceSnapshot else { throw AgentFailure.stale }
        return AgentDifference(
            action: action, kind: receipt.kind, entry: entry, sourceSnapshot: current, event: event, reversing: receipt)
    }
}
