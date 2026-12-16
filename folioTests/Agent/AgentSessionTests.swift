import Foundation
import GRDB
import Testing

@testable import folio

@MainActor
struct AgentSessionTests {
    private func current(_ session: LedgerSession) throws -> LedgerSnapshot {
        guard case .ready(let data) = session.state else { throw AgentFailure.stale }
        return data
    }

    @Test func firstLaunchSetsABaselineThenOnlyCommittedNewFilesAreQueued() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "ledger.sqlite")
        let original = try await LedgerStore.open(at: file)
        let opening = try #require(CreditCycle.date("2025-01-01"))
        _ = try await original.addAccount(name: "工资卡", kind: .bank, openingFen: 500_000, date: opening)
        let old = try await AgentTestLedger.load([AgentTestLedger.lunch], into: original)
        try await original.close()

        let session = LedgerSession(file: file)
        defer { session.lock() }
        await session.load()
        let initial = try current(session)
        let location = try session.reviewWorkspace(for: initial.revision)
        #expect(location.historical == [old])
        let agent = session.agent
        await agent.run(.ledger(initial, location, includingHistory: false), limitFen: 3_000)
        #expect(!FileManager.default.fileExists(atPath: location.database.path))
        session.preferences.set(true, forKey: "maskAmounts")
        #expect(throws: AgentFailure.stale) { try session.reviewWorkspace(for: initial.revision) }
        session.preferences.set(false, forKey: "maskAmounts")
        try await session.save { store in
            #expect(throws: AgentFailure.stale) { try session.reviewWorkspace(for: initial.revision) }
            try await AgentTestLedger.load([AgentTestLedger.refund], into: store)
        }
        #expect(throws: AgentFailure.stale) { try session.reviewWorkspace(for: initial.revision) }
        let imported = try current(session)
        session.lock()
        #expect(throws: AgentFailure.stale) { try session.reviewWorkspace(for: imported.revision) }
        await session.load()
        let refreshed = try current(session)
        let workspace = try session.reviewWorkspace(for: refreshed.revision)
        #expect(workspace == location)
        await agent.run(.ledger(refreshed, workspace, includingHistory: false), limitFen: 3_000)
        let db = try DatabaseQueue(path: workspace.database.path)
        let queued = try await db.read { try String.fetchAll($0, sql: "SELECT event_key FROM agent_tasks") }
        try db.close()
        #expect(queued.count == 1 && !queued.contains(old))
        await agent.run(.ledger(refreshed, workspace, includingHistory: true), limitFen: 3_000)
        guard case .ready(let data, let report) = agent.state else {
            Issue.record("Failed to refresh the manual review")
            return
        }
        #expect(data.revision == refreshed.revision && report.batches.count == 2)
        #expect(report.findings.first?.kind == .refund && report.reused == 1)

        let password = UUID().uuidString
        let backup = try await session.exportBackup(password: password)
        let review = try await session.reviewBackup(backup, password: password)
        try await session.restoreBackup(review, password: password)
        let restored = try current(session)
        let replacement = try session.reviewWorkspace(for: restored.revision)
        #expect(replacement.binding != location.binding)
        #expect(replacement.historical == Set(restored.imports.batches.map(\.id)))
        await agent.run(.ledger(restored, replacement, includingHistory: true), limitFen: 3_000)
        guard case .ready(_, let result) = agent.state else {
            Issue.record("Failed to review the restored ledger")
            return
        }
        #expect(result.reused == 0 && result.findings == report.findings)
        session.lock()
        if case .idle = agent.state {} else { Issue.record("The old report remained visible") }
    }

    @Test func demoIsIndependentAndDiscardsItsCheckpoints() async throws {
        let agent = AgentSession()
        for _ in 0..<2 {
            await agent.run(.demo, limitFen: 3000)
            guard case .ready(let snapshot, let report) = agent.state else {
                Issue.record("The demo could not run")
                return
            }
            #expect(report.reused == 0 && snapshot.cashFen == 504_000 && report.findings.count == 3)
            agent.clear()
        }
    }

    @Test func anInvalidDeviceMarkerCannotBlockRestoringTheLedger() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = LedgerSession(file: root.appending(path: "ledger.sqlite"))
        defer { session.lock() }
        await session.load()
        let old = try session.reviewWorkspace(for: current(session).revision)
        let password = UUID().uuidString
        let backup = try await session.exportBackup(password: password)
        try await session.save { store in
            _ = try await store.addAccount(name: "临时账户", kind: .bank, openingFen: 1200)
        }
        let review = try await session.reviewBackup(backup, password: password)
        let marker = old.database.deletingLastPathComponent().appending(path: "Binding")
        try FileManager.default.removeItem(at: marker)
        try FileManager.default.createDirectory(at: marker, withIntermediateDirectories: false)
        try await session.restoreBackup(review, password: password)
        let data = try current(session)
        #expect(data.isEmpty)
        #expect(try session.reviewWorkspace(for: data.revision).binding != old.binding)
    }
}
