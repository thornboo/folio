import Foundation
import GRDB
import Testing

@testable import folio

struct AgentClassificationTests {
    private func file(_ day: Int) throws -> StatementDocument {
        let text = """
            交易时间,商户,收支,金额,支付方式,交易状态,流水号
            2025-01-0\(day) 09:00:00,早安咖啡,支出,16.80,工资卡,成功,ORDER-\(day)
            """
        return try StatementReader.decode(Data(text.utf8), format: "csv", preferredSource: .wechat, alias: "")
    }

    private func seedCategories(_ store: LedgerStore) async throws {
        try await store.queue.write { db in
            try db.execute(
                sql: """
                    INSERT INTO categories(id,name,kind,parent_id) VALUES
                        ('personal','个人餐饮','expense',NULL),('trip','旅行开销','expense',NULL),
                        ('drink','饮品','expense','personal'),('trip-drink','饮品','expense','trip');
                    """)
        }
    }

    private func apply(_ entry: LedgerEntry, _ category: LedgerCategory, in store: LedgerStore) async throws -> String {
        let command = try LedgerCommand(UUID(), date: Date())
        try await store.queue.write { db in
            try AgentClassification.apply(db, command: command, entry: entry, category: category)
            try db.execute(
                sql: """
                    INSERT INTO agent_receipts(
                        request_id,task_id,group_id,item_index,item_count,digest,source_snapshot,kind,
                        transaction_id,posting_id,category_id,amount_minor)
                    VALUES (?,?,?,0,1,zeroblob(32),zeroblob(32),'classify',?,?,?,?)
                    """,
                arguments: [
                    command.id, UUID().uuidString, UUID().uuidString, entry.id,
                    entry.classification?.postingID, category.id, entry.amountFen,
                ])
        }
        return command.id
    }

    private func undo(_ entry: LedgerEntry, _ originalID: String, in store: LedgerStore) async throws {
        try await store.queue.write { db in
            let command = try LedgerCommand(UUID(), date: Date())
            try AgentClassification.undo(db, command: command, entry: entry, originalID: originalID)
        }
    }

    @Test func fileLabelsRemainSuggestionsWhileExplicitSelectionsAndClearsAreLocked() async throws {
        try await AgentTestLedger.withLedger { store, _ in
            let document = try file(2)
            let hint = try await store.previewImport(document)
            let choice = try await store.previewImport(document, options: .init(categories: [2: "餐饮"]))
            #expect(hint.items.first?.category == "餐饮")
            let request = UUID()
            try await store.commitImport(hint, requestID: request)
            await #expect(throws: LedgerError.mismatchedRetry) {
                try await store.commitImport(choice, requestID: request)
            }
            try await store.commitImport(store.previewImport(file(3), options: .init(categories: [2: "购物"])))
            try await store.commitImport(store.previewImport(file(4), options: .init(categories: [2: ""])))
            let entries = try await store.snapshot().entries
            #expect(entries.map(\.category) == [nil, "购物", "餐饮"])
            #expect(entries.map { $0.classification?.locked } == [true, true, false])
            #expect(entries.first?.classification?.exists == true)
            let next = try await store.previewImport(file(5))
            #expect(next.items.first?.category == "购物")
        }
    }

    @Test func importedCategoryChoicesDoNotBreakLegacyRequestReplays() async throws {
        try await AgentTestLedger.withLedger { store, _ in
            let preview = try await store.previewImport(file(2))
            let item = try #require(preview.items.first)
            let request = UUID()
            let batch = try await store.commitImport(preview, requestID: request)
            // Reproduce the v6 digest stored before an explicit selection could affect the lock.
            let legacy = StatementValues.digest([
                preview.document.source.rawValue, preview.document.scope, "0", item.line.id,
                item.accountID ?? "", item.category ?? "", "false", "post",
            ])
            try await store.queue.write { db in
                try db.execute(sql: "UPDATE import_batches SET payload_hash=? WHERE id=?", arguments: [legacy, batch])
            }
            #expect(try await store.commitImport(preview, requestID: request) == batch)
            #expect(try await store.snapshot().entries.count == 1)
        }
    }

    @Test func confirmedClassificationDoesNotBecomeTheNextImportsDefault() async throws {
        try await AgentTestLedger.withLedger { store, _ in
            try await seedCategories(store)
            let batch = try await store.commitImport(store.previewImport(file(2)))
            let before = try await store.snapshot()
            let entry = try #require(before.entries.first)
            let category = try #require(before.expenseCategories.first { $0.id == "trip" })
            let originalPlan = try await store.retainedImportEntries(batch)
            #expect(originalPlan.isEmpty)
            let id = try await apply(entry, category, in: store)
            let protected = try await store.retainedImportEntries(batch)
            #expect(protected == [entry.id])
            await #expect(throws: ImportError.stale) {
                try await store.undoImport(batch, expectedRetained: originalPlan)
            }
            let current = try #require(try await store.snapshot().entries.first)
            #expect(current.classification?.agentAssigned == true)
            #expect(current.category == "旅行开销")
            #expect(try await store.previewImport(file(3)).items.first?.category == "餐饮")
            try await undo(current, id, in: store)
            let restored = try await store.snapshot()
            #expect(restored.entries.first?.classification == entry.classification)
            #expect(restored.cashFen == before.cashFen)
            #expect(try await store.retainedImportEntries(batch) == originalPlan)
            await #expect(throws: ImportError.stale) {
                try await store.undoImport(batch, expectedRetained: protected)
            }
            try await store.undoImport(batch, expectedRetained: originalPlan)
            #expect(try await store.snapshot().entries.first?.isReversed == true)
        }
    }

    @Test func replacingAnExpenseRespectsAClearedCategoryButDoesNotLockAnUntouchedOne() async throws {
        try await AgentTestLedger.withLedger { store, _ in
            let bank = try #require(try await store.snapshot().accounts.first?.id)
            for (hadCategory, separateClear) in [(true, true), (true, false), (false, false)] {
                let id = try await store.record(
                    .init(kind: .expense, amountFen: 500, accountID: bank, category: hadCategory ? "餐饮" : nil))
                let entry = try #require(try await store.snapshot().entries.first { $0.id == id })
                var edit = entry.draft
                edit.category = nil
                if separateClear {
                    let cleared = try await store.updateEntry(id: id, to: edit, date: entry.occurredAt)
                    #expect(cleared == id)
                }
                edit.memo = "晚餐面馆"
                let updated = try await store.updateEntry(id: id, to: edit, date: entry.occurredAt)
                let data = try await store.snapshot()
                let current = try #require(data.entries.first { $0.id == updated })
                #expect(current.category == nil)
                #expect(current.classification?.locked == hadCategory)
                #expect(current.classification?.exists == hadCategory)
                let book = AgentActionBook(snapshot: data, binding: UUID(), history: [])
                #expect(book.expenses.contains { $0.id == updated } == !hadCategory)
            }
        }
    }

    @Test func sameNamedChildrenKeepTheirIdentityAndNeverCreateAFlattenedRoot() async throws {
        try await AgentTestLedger.withLedger { store, _ in
            try await seedCategories(store)
            let account = try #require(try await store.snapshot().accounts.first)
            let id = try await store.record(.init(kind: .expense, amountFen: 980, accountID: account.id))
            let before = try await store.snapshot()
            let entry = try #require(before.entries.first)
            let category = try #require(before.expenseCategories.first { $0.id == "trip-drink" })
            #expect(category.path == "旅行开销 / 饮品")
            #expect(before.expenseCategories.contains { $0.path == "个人餐饮 / 饮品" })
            _ = try await apply(entry, category, in: store)
            let classified = try #require(try await store.snapshot().entries.first)
            var edit = classified.draft
            edit.memo = "下午茶"
            let replacement = try await store.updateEntry(id: id, to: edit, date: classified.occurredAt)
            let after = try await store.snapshot()
            #expect(after.entries.first { $0.id == replacement }?.classification?.categoryID == category.id)
            #expect(after.expenseCategories == before.expenseCategories)
        }
    }

    @Test func undoDistinguishesMissingDetailsFromAnExistingProjectWithNoCategory() async throws {
        try await AgentTestLedger.withLedger { store, _ in
            try await seedCategories(store)
            let account = try #require(try await store.snapshot().accounts.first)
            let first = try await store.record(.init(kind: .expense, amountFen: 780, accountID: account.id))
            try await store.record(.init(kind: .expense, amountFen: 820, accountID: account.id))
            try await store.queue.write { db in
                try db.execute(
                    sql: """
                        INSERT INTO projects(id,name) VALUES ('trip-project','旅途');
                        INSERT INTO tags(id,name) VALUES ('tag','聚会');
                        INSERT INTO posting_details(posting_id,project_id,operation_id)
                        SELECT id,'trip-project',transaction_id FROM postings
                            WHERE transaction_id=? AND amount_minor>0;
                        INSERT INTO posting_tags(posting_id,tag_id) SELECT posting_id,'tag' FROM posting_details;
                        """, arguments: [first])
            }
            let before = try await store.snapshot()
            let category = try #require(before.expenseCategories.first { $0.id == "drink" })
            for entry in before.entries {
                #expect(entry.classification?.exists == (first == entry.id))
                let action = try await apply(entry, category, in: store)
                let current = try #require(try await store.snapshot().entries.first { $0.id == entry.id })
                #expect(current.classification?.projectID == entry.classification?.projectID)
                try await undo(current, action, in: store)
            }
            let after = try await store.snapshot()
            #expect(after.entries.map(\.classification) == before.entries.map(\.classification))
            let tags = try await store.queue.read { db in
                try Int.fetchOne(db, sql: "SELECT count(*) FROM posting_tags")
            }
            #expect(tags == 1)
        }
    }

    @Test func archivedParentLockedRowsAndNewManualEditsRefuseStaleWrites() async throws {
        try await AgentTestLedger.withLedger { store, _ in
            try await seedCategories(store)
            try await store.commitImport(store.previewImport(file(2)))
            let before = try await store.snapshot()
            let entry = try #require(before.entries.first)
            let category = try #require(before.expenseCategories.first { $0.id == "trip-drink" })
            let sibling = try #require(before.expenseCategories.first { $0.id == "drink" })
            try await store.queue.write { db in
                try db.execute(sql: "UPDATE categories SET archived_at=1 WHERE id='personal'")
            }
            await #expect(throws: AgentFailure.stale) { try await apply(entry, sibling, in: store) }
            let action = try await apply(entry, category, in: store)
            let current = try #require(try await store.snapshot().entries.first)
            var edit = current.draft
            edit.category = "购物"
            try await store.updateEntry(id: entry.id, to: edit, date: current.occurredAt)
            let updated = try #require(try await store.snapshot().entries.first)
            await #expect(throws: AgentFailure.stale) { try await undo(current, action, in: store) }
            await #expect(throws: AgentFailure.stale) { try await apply(updated, category, in: store) }
            #expect(try await store.snapshot().entries.first?.category == "购物")
        }
    }
}
