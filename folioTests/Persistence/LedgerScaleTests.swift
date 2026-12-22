import Foundation
import Testing

@testable import folio

/// The ordinary run uses one month. Set FOLIO_SCALE_TEST=1 in the test
/// environment to measure 3, 5 and 10 years through the same production APIs.
struct LedgerScaleTests {
    private let large = ProcessInfo.processInfo.environment["FOLIO_SCALE_TEST"] == "1"

    private func export(_ months: Range<Int>) -> Data {
        var csv = "日期,类型,金额,一级分类,账户1,商户,账单ID\n"
        for month in months {
            for day in 1...25 {
                let date = String(format: "%04d-%02d-%02d", 2015 + month / 10, month % 10 + 3, day)
                csv += "\(date) 08:00:00,支出,10,餐饮,工资卡,云朵咖啡,\(date)-1\n"
                csv += "\(date) 12:00:00,支出,20,餐饮,工资卡,午餐,\(date)-2\n"
                csv += "\(date) 17:00:00,支出,60,购物,工资卡,超市,\(date)-3\n"
                let last = day == 1 ? "收入,3000,工资,工资卡,公司" : "支出,3,交通,工资卡,地铁"
                csv += "\(date) 20:00:00,\(last),\(date)-4\n"
            }
        }
        return Data(csv.utf8)
    }

    @Test func growingHistoryKeepsBalancesSearchAndReportsConsistent() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "ledger.sqlite")
        var store = try await LedgerStore.open(at: file)
        do {
            let opening = try #require(CreditCycle.date("2018-01-01"))
            _ = try await store.addAccount(name: "工资卡", kind: .bank, openingFen: 500_000, date: opening)
            var previous = 0
            for count in large ? [30, 50, 100] : [1] {
                var start = ContinuousClock.now
                func lap(_ stage: String) {
                    let end = ContinuousClock.now
                    if large { print("FOLIO_SCALE \(count*100) \(stage) \(end-start)") }
                    start = end
                }

                let csv = export(previous..<count)
                let before = try await store.snapshot()
                start = .now
                let document = try LegacyReader.decode(csv, format: "csv", provider: .iCost)
                lap("parse")
                let plan = try LegacyPlanner.preview(document, snapshot: before)
                lap("preview")
                try #require(plan.totals.added == (count - previous) * 100 && plan.canSave)
                try await store.commitLegacy(plan)
                lap("commit")

                let end = String(format: "%04d-%02d-25", 2015 + (count - 1) / 10, (count - 1) % 10 + 3)
                let day = try #require(CreditCycle.date(end))
                try await store.close()
                start = .now
                store = try await LedgerStore.open(at: file)
                lap("open")
                let snapshot = try await store.snapshot(on: day)
                lap("snapshot")
                let coffees = snapshot.entries.count { $0.matchesLedgerSearch("云朵咖啡") }
                lap("search")
                let report = try SmallSpending(entries: snapshot.entries, today: end, limitFen: 3000)
                let issues = LedgerHealth(snapshot: snapshot).issues
                lap("reports")
                let again = try LegacyPlanner.preview(document, snapshot: snapshot)
                lap("replay")
                #expect(again.totals.duplicates == document.rows.count && !again.canSave)
                #expect(snapshot.entries.count == count * 100 && coffees == count * 25)
                #expect(snapshot.entries.filter(\.historical).count == min(30, count) * 100)
                #expect(snapshot.cashFen == 500_000 + Int64(max(count - 30, 0)) * 67_800)
                #expect(snapshot.entries.reduce(0) { $0 + $1.expenseFen } == Int64(count) * 232_200)
                #expect(snapshot.entries.reduce(0) { $0 + $1.incomeFen } == Int64(count) * 300_000)
                #expect(report.totalFen == 82_200 && issues.isEmpty)
                previous = count
            }
            if large {
                let password = UUID().uuidString
                let start = ContinuousClock.now
                let backup = try await LedgerBackup.export(store, password: password)
                print("FOLIO_SCALE 10000 backup \(ContinuousClock.now-start)")
                try await store.close()
                let destination = folder.appending(path: "restored/ledger.sqlite")
                store = try await LedgerStore.open(at: destination)
                let vault = RecoveryVault(ledgerFile: destination)
                let restoring = ContinuousClock.now
                try await LedgerBackup.restore(backup, password: password, to: store, recovery: vault)
                print("FOLIO_SCALE 10000 restore \(ContinuousClock.now-restoring)")
                let restored = try await store.snapshot()
                #expect(restored.cashFen == 5_246_000 && restored.entries.count == 10_000)
                #expect(restored.legacyBatches.count == 3)
                let all = try LegacyReader.decode(export(0..<100), format: "csv", provider: .iCost)
                let replay = try LegacyPlanner.preview(all, snapshot: restored)
                #expect(replay.totals.duplicates == 10_000 && !replay.canSave)
            }
            try await store.close()
        } catch {
            try? await store.close()
            throw error
        }
    }
}
