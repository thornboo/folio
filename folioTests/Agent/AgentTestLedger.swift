import Foundation
import Testing

@testable import folio

enum AgentTestLedger {
    static let lunch = "2025-01-02 12:32:00,云朵面馆,支出,28.50,工资卡,成功,WX001"
    static let refund = "2025-01-02 12:49:00,云朵面馆,收入,8.50,工资卡,退款成功,WX002"

    static func withLedger(_ work: (LedgerStore, URL) async throws -> Void) async throws {
        let dir = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "ledger.sqlite")
        let store = try await LedgerStore.open(at: url)
        do {
            let start = try #require(CreditCycle.date("2025-01-01"))
            _ = try await store.addAccount(name: "工资卡", kind: .bank, openingFen: 500_000, date: start)
            try await work(store, url)
            try await store.close()
        } catch {
            try? await store.close()
            throw error
        }
    }

    @discardableResult
    static func load(
        _ rows: [String], into store: LedgerStore, source: StatementSource = .wechat,
        alias: String = ""
    ) async throws -> String {
        let csv = (["交易时间,商户,收支,金额,支付方式,交易状态,流水号"] + rows).joined(separator: "\n")
        let statement = try StatementReader.decode(
            Data(csv.utf8), format: "csv", preferredSource: source, alias: alias)
        return try await store.commitImport(store.previewImport(statement))
    }
}
