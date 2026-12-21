import Foundation
import Testing

@testable import folio

@MainActor
struct MailSyncTests {
    /// Each IMAP connection sees a snapshot of the same fictional mailbox.
    private final class Server: @unchecked Sendable {
        private let lock = NSLock()
        private var messages: [Int: Data] = [:]
        private var connections = [ExampleIMAPStream]()

        func deliver(_ data: Data, uid: Int) { lock.withLock { messages[uid] = data } }

        func connect() -> ExampleIMAPStream {
            lock.withLock {
                let connection = ExampleIMAPStream(messages: messages)
                connections.append(connection)
                return connection
            }
        }

        func bodies() async -> Int {
            var total = 0
            for stream in lock.withLock({ connections }) {
                total += await stream.commands().filter { $0 == "UID FETCH BODY" }.count
            }
            return total
        }
    }

    private func message(_ files: [String]) -> Data {
        var lines = [
            "From: bills@example.invalid", "Subject: 虚构导出账单", "Date: Wed, 8 Jan 2025 10:00:00 +0800",
            "MIME-Version: 1.0", "Content-Type: multipart/mixed; boundary=sample", "",
        ]
        for (index, file) in files.enumerated() {
            lines += [
                "--sample", "Content-Type: text/csv", "Content-Disposition: attachment; filename=export\(index).csv",
                "Content-Transfer-Encoding: base64", "", Data(file.utf8).base64EncodedString(),
            ]
        }
        return Data((lines + ["--sample--", ""]).joined(separator: "\r\n").utf8)
    }

    @Test func backgroundDiscoveryThenForegroundPostingUsesTheSameLimitsAndDoesNotReplay() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        let server = Server()
        let ledger = f.ledger
        let sync = ledger.mailSync
        ledger.simulatedMailbox = { _ in server.connect() }
        let service = try ledger.mailboxService()
        let workspace = try ledger.reviewWorkspace(for: f.data.revision)
        let key = DeviceKeychainItem(
            service: MailboxService.serviceName, account: workspace.binding, unavailable: MailboxError.storage)
        defer { try? key.remove() }
        let account = try MailboxAccount(provider: .qq, login: "demo@qq.com", sender: "bills@example.invalid")
        try await service.save(account, secret: "offline-only")
        #expect(!sync.track(account).enabled)
        for source in [StatementSource.wechat, .bank] {
            let book = try await ledger.postingBook()
            let bank = try #require(book.accounts.first { $0.name == "工资卡" })
            try await ledger.enablePosting(
                PostingDraft(
                    provider: source, accountID: bank.id, merchant: nil, input: .statements, singleFen: 3000,
                    dailyFen: 4000, monthlyFen: 5000, days: nil), in: book)
        }
        try sync.configure(account, enabled: true, sources: [.wechat, .bank], in: ledger)
        #expect(await sync.refresh(in: ledger, background: false))
        try f.setTime("2025-01-08 12:00:00")
        let before = try f.data
        let payment = "交易时间,商户,收支,金额,支付方式,当前状态,交易单号\n" + f.bill("PAY-001", "16.80")
        let bank =
            "交易时间,对方户名,借方发生额,贷方发生额,交易账户,交易状态,流水号\n"
            + "2025-01-07 12:00:03,微信支付-云朵小铺,16.80,,工资卡,已入账,CARD-001"
        let broken = "From: bills@example.invalid\r\nSubject: 虚构账单\r\nContent-Type: multipart/mixed\r\n\r\nbad"
        server.deliver(Data(broken.utf8), uid: 100)
        server.deliver(message([bank, payment + "\n" + f.bill("BIG-02", "88")]), uid: 101)
        server.deliver(message(["无法识别的附件"]), uid: 102)
        ledger.preferences.set(true, forKey: "maskAmounts")
        #expect(await !ledger.refreshMailInBackground())
        #expect(sync.track(account).cursor == 0)
        ledger.preferences.set(false, forKey: "maskAmounts")
        #expect(await ledger.refreshMailInBackground())
        #expect(sync.pending.count == 3 && sync.track(account).cursor == 102)
        #expect(await server.bodies() == 0)
        #expect(try f.data.revision == before.revision)
        sync.clear()
        sync.restore(workspace, in: ledger)
        #expect(await sync.refresh(in: ledger, background: false))
        let after = try f.data
        #expect(after.cashFen == before.cashFen.map { $0 - 1680 })
        #expect(after.imports.pending.contains { $0.reason == .postingSingle })
        #expect(after.imports.pending.contains { $0.reason == .candidate })
        #expect(sync.pending.map(\.reason) == [.incomplete, .unreadable])
        let book = try await ledger.postingBook()
        let rule = try #require(book.rules.first { $0.draft.provider == .wechat })
        #expect(book.usage(for: rule).todayFen == 1680)
        #expect(await sync.refresh(in: ledger, background: false, force: account.id))
        #expect(await server.bodies() == 3)
        #expect(try f.data.revision == after.revision)
        let batch = try #require(after.imports.batches.first { $0.source == .wechat && $0.fromMailbox })
        try await ledger.save { try await $0.undoImport(batch.id) }
        #expect(try f.data.cashFen == before.cashFen)
        // Another matching email arrives, but authorization is revoked before opening the app.
        server.deliver(message([payment.replacingOccurrences(of: "PAY-001", with: "PAY-003")]), uid: 103)
        #expect(await ledger.refreshMailInBackground())
        try sync.configure(account, enabled: false, sources: [], in: ledger)
        #expect(sync.pending.first { $0.uid == 103 }?.reason == .permission)
        #expect(sync.track(account).sources.isEmpty)
        #expect(await server.bodies() == 3)
        #expect(try f.data.cashFen == before.cashFen)
        try await service.remove(account)
        try sync.prune(to: [], in: ledger)
        #expect(sync.pending.isEmpty)
    }
}
