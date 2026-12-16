import Foundation

/// The demo owns an ephemeral ledger. The caller never supplies a store or a file URL.
enum AgentDemo {
    static func snapshot() async throws -> LedgerSnapshot {
        try Task.checkCancellation()
        guard let opening = CreditCycle.date("2025-01-01"), let day = CreditCycle.date("2025-01-02")
        else { throw LedgerError.invalidDate }

        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try BackupFiles.protectedDirectory(at: folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try await LedgerStore.open(at: folder.appending(path: "demo.sqlite"))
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
            let result = try await store.snapshot(on: day)
            try await store.close()
            return result
        } catch {
            try? await store.close()
            throw error
        }
    }
}
