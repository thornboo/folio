import Foundation
import GRDB

extension LedgerStore {
    func submitAgentDecision(_ approval: AgentApproval) async throws {
        let plan = approval.plan
        try await queue.write { db in
            // A retry after a successful write only reads its receipts. A stale
            // credential can never authorize new work in this ledger.
            if try AgentReceipts.recorded(db, group: plan.steps) { return }
            try Task.checkCancellation()
            try approval.consume(on: queue)
            let book = try AgentActionBook(
                snapshot: Self.snapshot(db, on: Date()), binding: plan.steps.binding,
                taskID: plan.steps.taskID, history: AgentReceipts.history(db))
            let current = try plan.validate(in: book)
            for (index, change) in current.enumerated() {
                let command = try LedgerCommand(plan.steps.requests[index], date: Date())
                if let receipt = change.reversing {
                    try Self.reverseAgentChange(db, command: command, change: change, receipt: receipt)
                    try command.log(
                        db, entity: "agent_undo", key: plan.id.uuidString, field: plan.steps.taskID.uuidString,
                        old: receipt.id, new: plan.steps.digest.base64EncodedString())
                } else {
                    try Self.applyAgentChange(db, command: command, change: change, group: plan.steps, index: index)
                }
            }
            guard try AgentReceipts.recorded(db, group: plan.steps) else { throw LedgerError.inconsistentData }
        }
    }

    private static func applyAgentChange(
        _ db: Database, command: LedgerCommand, change: AgentDifference, group: AgentStepGroup, index: Int
    ) throws {
        let entry = change.entry
        var refundID: String?
        switch change.kind {
        case .classify:
            guard let category = change.category else { throw AgentFailure.invalidRequest }
            try AgentClassification.apply(db, command: command, entry: entry, category: category)
            if change.action.pickedCategory {
                try command.log(
                    db, entity: "agent_receipts", key: command.id, field: "chosen_category_id", new: category.id)
            }
        case .link, .refund:
            guard let event = change.event else { throw AgentFailure.invalidRequest }
            // Credit returns require a user's explicit review of the original
            // account. A cash-refund proposal must not gain this capability.
            if change.kind == .refund, try cashAccounts(db, matching: entry.draft.accountID).isEmpty {
                throw AgentFailure.stale
            }
            let resolution: ImportResolution = change.kind == .link ? .match(entry.id) : .refund(expense: entry.id)
            guard let target = try resolveImport(db, event: event, as: resolution, decision: command) else {
                throw AgentFailure.stale
            }
            if change.kind == .refund { refundID = target }
        }
        let postingID = change.kind == .classify ? entry.classification?.postingID : nil
        try db.execute(
            sql: """
                INSERT INTO agent_receipts(
                    request_id,task_id,group_id,digest,source_snapshot,item_index,item_count,kind,
                    transaction_id,source_id,posting_id,category_id,refund_id,amount_minor
                ) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?)
                """,
            arguments: [
                command.id, group.taskID.uuidString, group.id.uuidString, group.digest, change.sourceSnapshot,
                index, group.requests.count, change.kind.rawValue, entry.id, change.event?.id,
                postingID, change.category?.id, refundID, change.amountFen,
            ])
    }

    static func verifyAgentReceipt(_ db: Database, requestID: String, automatic: Bool) throws {
        // Old values are part of the receipt proof, not free-form instructions
        // from a possibly damaged activity log.
        let provenance = automatic ? "v_agent_rule_provenance" : "v_agent_receipt_provenance"
        let audit = automatic ? "v_agent_rule_audit" : "v_agent_receipt_audit"
        let entity = automatic ? "agent_rule_receipts" : "agent_receipts"
        guard
            try String.fetchOne(
                db,
                sql: """
                    SELECT p.request_id FROM \(provenance) p
                    JOIN \(audit) a ON a.request_id=p.request_id
                    JOIN change_log h ON h.operation_id=p.request_id AND h.entity=?
                        AND h.entity_id=p.request_id AND h.field='proof' AND h.new_value=a.proof
                    WHERE p.request_id=?
                    """, arguments: [entity, requestID]) == requestID
        else { throw LedgerError.inconsistentData }
    }

    private static func reverseAgentChange(
        _ db: Database, command: LedgerCommand, change: AgentDifference, receipt: AgentReceipt
    ) throws {
        try verifyAgentReceipt(db, requestID: receipt.id, automatic: receipt.rule != nil)
        switch receipt.kind {
        case .classify:
            try AgentClassification.undo(
                db, command: command, entry: change.entry, originalID: receipt.id, grantID: receipt.rule?.grantID)
        case .link:
            guard let event = change.event else { throw AgentFailure.stale }
            try unlinkImport(db, event: event, command: command)
        case .refund:
            guard let refundID = receipt.refundID else { throw AgentFailure.stale }
            try reverseEntry(db, command: command, transactionID: refundID)
        }
    }
}
