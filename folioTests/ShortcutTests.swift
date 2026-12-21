import AppIntents
import Foundation
import Testing

@testable import folio

@MainActor
struct ShortcutTests {
    @Test func coldLaunchAndDraftNavigationAreOneShot() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        let ledger = f.ledger
        await ledger.lock().value
        let draft = try #require(SpokenExpense("支付宝买咖啡 19.9 元"))
        await #expect(throws: ShortcutFailure.unavailable) { try await ledger.openShortcut(.entry(draft)) }

        let reopened = LedgerSession(file: f.file)
        defer { reopened.lock() }
        async let opening: Void = reopened.load()
        try await reopened.openShortcut(.entry(draft))
        await opening
        let request = try #require(reopened.shortcut)
        await #expect(throws: ShortcutFailure.busy) { try await reopened.openShortcut(.inbox) }
        #expect(reopened.takeShortcut(request.id) == .entry(draft))
        #expect(reopened.takeShortcut(request.id) == nil)
        guard case .ready(let snapshot) = reopened.state else {
            Issue.record("Missing ledger")
            return
        }
        #expect(snapshot.entries.count == 1)
        #expect(LedgerSheet.record(nil, draft: draft).requiresVisibleAmounts(in: snapshot))
        try await reopened.openShortcut(.inbox)
        await reopened.lock().value
        #expect(reopened.shortcut == nil)
    }

    @Test func fundsUseThePlanOnlyWithVisibleAmountsAndThisLedgersConsent() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        let ledger = f.ledger
        let bank = try #require(try f.data.accounts.first { $0.name == "工资卡" })
        try await ledger.save { store in
            try await store.addBill(name: "房租", amountFen: 180_000, dueOn: BusinessDay.local(.now), accountID: bank.id)
        }
        let snapshot = try f.data
        let fen = try #require(snapshot.plan.projection?.discretionaryFen)
        #expect(fen == 318_750 && fen != snapshot.cashFen)
        #expect(try await ledger.shortcutFunds() == nil)
        ledger.preferences.set(UUID().uuidString, forKey: LedgerSession.spokenFundsKey)
        #expect(try await ledger.shortcutFunds() == nil)
        let workspace = try ledger.reviewWorkspace(for: snapshot.revision)
        ledger.preferences.set(workspace.binding.uuidString, forKey: LedgerSession.spokenFundsKey)
        #expect(try await ledger.shortcutFunds() == "未来 30 天还能花 3187.50 元。")
        try ledger.updateReconciliation { plan, _ in
            plan.configure(.monthly, sources: [.wechat], today: BusinessDay.local(.now))
        }
        #expect(try await ledger.shortcutFunds() == "未来 30 天预计可支配 3187.50 元，请在 folio 核对账单。")
        ledger.preferences.set(true, forKey: "maskAmounts")
        #expect(try await ledger.shortcutFunds() == nil)
    }

    @Test func receivesFilesAndDataAtomicallyAndDeduplicates() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        let ledger = f.ledger
        let before = try f.data
        let csv = Data(("交易时间,商户,收支,金额,支付方式,当前状态,交易单号\n" + f.bill("SC-1", "9")).utf8)
        let path = f.file.deletingLastPathComponent().appending(path: "账单.csv")
        try csv.write(to: path)
        let urlFile = IntentFile(fileURL: path)
        let sameData = IntentFile(data: csv, filename: "another.csv", type: .commaSeparatedText)
        let photo = IntentFile(data: ReceiptVisionTests.sample(), filename: "截图.png", type: .png)
        let root = try #require(ledger.shareRoot)
        let folder = try ShareFolder(root: root)
        let invalid = IntentFile(data: Data("bad".utf8), filename: "bad.zip")
        await #expect(throws: ShareFailure.unsupported) { try await ledger.receiveShortcut([urlFile, invalid]) }
        #expect(try folder.files().isEmpty)
        try await ledger.receiveShortcut([urlFile, sameData, photo])
        try await ledger.receiveShortcut([sameData])
        let files = try folder.files()
        #expect(files.map(\.kind) == [.csv, .image])
        #expect(files.allSatisfy { $0.origin == .shortcut(nil) })
        let first = try #require(files.first)
        #expect(try folder.data(for: first) == csv)
        #expect(ledger.shortcut?.destination == .inbox)
        #expect(try f.data.revision == before.revision)
    }
}
