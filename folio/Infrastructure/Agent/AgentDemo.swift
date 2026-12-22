import Foundation
import GRDB

/// Each read-only walkthrough and interactive practice owns a different temporary
/// ledger. The caller cannot supply an existing file, account or database.
final class AgentDemo: Sendable {
    let day: Date
    private let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    var file: URL { folder.appending(path: "demo.sqlite") }

    private init() throws {
        guard let day = CreditCycle.date("2025-01-02") else { throw LedgerError.invalidDate }
        self.day = day
        try BackupFiles.protectedDirectory(at: folder)
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    static func snapshot() async throws -> LedgerSnapshot {
        try await AgentDemo().seed(interactive: false)
    }

    static func practice() async throws -> AgentDemo {
        let demo = try AgentDemo()
        _ = try await demo.seed(interactive: true)
        return demo
    }

    private func seed(interactive: Bool) async throws -> LedgerSnapshot {
        try Task.checkCancellation()
        guard let opening = CreditCycle.date("2025-01-01") else { throw LedgerError.invalidDate }
        let store = try await LedgerStore.open(at: file)
        do {
            _ = try await store.addAccount(name: "工资卡", kind: .bank, openingFen: 500_000, date: opening)
            for name in ["01-alipay.csv", "02-bank.csv", "03-wechat.xlsx", "04-unionpay.csv"] {
                try Task.checkCancellation()
                guard let url = Bundle.main.url(forResource: name, withExtension: nil) else {
                    throw ImportError.access
                }
                let document = try await StatementReader.read(url, preferredSource: nil, alias: "")
                let preview = try await store.previewImport(document)
                try await store.commitImport(preview)
            }
            if interactive { try await Self.addPracticeExamples(to: store) }
            let result = try await store.snapshot(on: day)
            try await store.close()
            return result
        } catch {
            try? await store.close()
            throw error
        }
    }

    private static func addPracticeExamples(to store: LedgerStore) async throws {
        // Identical copies count as one reference. In the practice ledger,
        // hold that match for the user to try linking and undoing it.
        let csv = """
            交易时间,对方户名,借方发生额,贷方发生额,交易账户,交易状态,流水号
            2025-01-02 18:08:20,云朵便利店,11.50,,工资卡,已入账,DEMO-BANK-003
            2025-01-02 18:08:20,云朵便利店,11.50,,工资卡,已入账,DEMO-BANK-003
            """
        let bank = try StatementReader.decode(Data(csv.utf8), format: "csv", preferredSource: .bank, alias: "")
        guard let row = bank.lines.first?.row else { throw ImportError.access }
        let practice = ImportOptions(reviewReasons: [row: .candidate])
        try await store.commitImport(store.previewImport(bank, options: practice))
        // These existing choices live only in this practice ledger.
        try await store.queue.write { db in
            for (parent, child) in [("餐饮", "正餐"), ("购物", "日用")] {
                try db.execute(
                    sql: """
                        INSERT INTO categories(id,name,kind,parent_id)
                        SELECT ?,?,'expense',id FROM categories
                        WHERE kind='expense' AND parent_id IS NULL AND name=? AND archived_at IS NULL
                        """, arguments: [UUID().uuidString, child, parent])
                guard db.changesCount == 1 else { throw LedgerError.inconsistentData }
            }
        }
    }
}
