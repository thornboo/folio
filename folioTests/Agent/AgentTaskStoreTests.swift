import Foundation
import GRDB
import Testing

@testable import folio

struct AgentTaskStoreTests {
    @Test func upgradesDeviceV1WithoutLosingWorkAndKeepsOnlyPendingIdentifiers() async throws {
        try await AgentTestLedger.withLedger { _, url in
            let workspace = try await AgentWorkspace.current(beside: url)
            let first = try await AgentTaskStore.open(workspace)
            let job = try await first.claim(key: "old", fingerprint: "current", total: 0)
            try await first.checkpoint(job, page: [], state: .succeeded)
            try first.close()
            let device = try DatabaseQueue(path: workspace.database.path)
            try await device.write { db in
                try db.execute(
                    sql: """
                        DROP TABLE agent_steps;
                        DELETE FROM grdb_migrations WHERE identifier='agent_002_pending_steps';
                        PRAGMA user_version=1;
                        """)
            }
            try device.close()
            let upgraded = try await AgentTaskStore.open(workspace)
            let recovered = try await upgraded.claim(key: "old", fingerprint: "current", total: 0)
            #expect(recovered.id == job.id && recovered.state == .succeeded)
            let group = AgentStepGroup(
                binding: workspace.binding, taskID: UUID(), id: UUID(), requests: [UUID(), UUID()],
                digest: Data(repeating: 5, count: 32), isUndo: true)
            try await upgraded.stage(group)
            try upgraded.close()
            let reopened = try await AgentTaskStore.open(workspace)
            #expect(try await reopened.pendingSteps() == [group])
            try await reopened.finish(group)
            #expect(try await reopened.pendingSteps().isEmpty)
            try await AgentWorkspace.invalidate(beside: url)
            let next = try await AgentWorkspace.current(beside: url)
            let restored = try await AgentTaskStore.open(next)
            await #expect(throws: AgentFailure.stale) { try await restored.stage(group) }
            try restored.close()
            try reopened.close()
        }
    }

    @Test func aMalformedOrNewerCacheFailsClosedAndLeavesTheLedgerUsable() async throws {
        try await AgentTestLedger.withLedger { ledger, url in
            let workspace = try await AgentWorkspace.current(beside: url)
            let jobs = try await AgentTaskStore.open(workspace)
            let job = try await jobs.claim(key: "batch", fingerprint: "A", total: 0)
            try await jobs.checkpoint(job, page: [], state: .succeeded)
            try jobs.close()
            let device = try DatabaseQueue(path: workspace.database.path)
            try await device.write { db in
                try db.execute(sql: "ALTER TABLE agent_tasks RENAME COLUMN total TO missing_total")
            }
            let malformed = try await AgentTaskStore.open(workspace)
            await #expect(throws: RowDecodingError.self) {
                try await malformed.claim(key: "batch", fingerprint: "A", total: 0)
            }
            try malformed.close()
            try await device.write { db in try db.execute(sql: "PRAGMA user_version=3") }
            try device.close()
            await #expect(throws: AgentFailure.invalidCheckpoint) { try await AgentTaskStore.open(workspace) }
            #expect(try await ledger.snapshot().cashFen == 500_000)
        }
    }

    @Test func leasesFenceLateAndRepeatedWorkAndReclaimAfterACrash() async throws {
        try await AgentTestLedger.withLedger { _, url in
            let location = try await AgentWorkspace.current(beside: url)
            let first = try AgentTaskStore(workspace: location, processID: UUID())
            let old = try await first.claim(key: "batch", fingerprint: "A", total: 2)
            await #expect(throws: AgentFailure.busy) {
                try await first.claim(key: "batch", fingerprint: "A", total: 2)
            }
            let one = AgentFinding(eventID: "one", kind: .review, transactionID: nil)
            try await first.checkpoint(old, page: [one], state: .running)
            await #expect(throws: AgentFailure.stale) { try await first.checkpoint(old, page: [one], state: .running) }
            let second = try AgentTaskStore(workspace: location, processID: UUID())
            let resumed = try await second.claim(key: "batch", fingerprint: "A", total: 2)
            #expect(resumed.id == old.id && resumed.revision > old.revision && resumed.findings == [one])
            let two = AgentFinding(eventID: "two", kind: .review, transactionID: nil)
            var stale = old
            stale.findings.append(one)
            await #expect(throws: AgentFailure.stale) {
                try await first.checkpoint(stale, page: [two], state: .succeeded)
            }
            await #expect(throws: DatabaseError.self) {
                try await second.checkpoint(resumed, page: [one], state: .succeeded)
            }
            try await second.checkpoint(resumed, page: [two], state: .succeeded)
            let complete = try await second.claim(key: "batch", fingerprint: "A", total: 2)
            #expect(complete.state == .succeeded && complete.findings == [one, two])
            try first.close()
            try second.close()
        }
    }

    @Test func expiryCancellationAndManualRestartHaveDistinctSemantics() async throws {
        let store = try AgentTaskStore()
        let now = Date()
        let old = try await store.claim(key: "input", fingerprint: "1", total: 3, now: now)
        let after = now.addingTimeInterval(65)
        await #expect(throws: AgentFailure.stale) {
            try await store.checkpoint(old, page: [], state: .paused, now: after)
        }
        let job = try await store.claim(key: "input", fingerprint: "1", total: 3, now: after)
        #expect(job.revision > old.revision)
        try await store.checkpoint(job, page: [], state: .cancelled, now: after)
        let stopped = try await store.claim(key: "input", fingerprint: "2", total: 2, now: after)
        #expect(stopped.state == .cancelled)
        let retry = try await store.claim(key: "input", fingerprint: "2", total: 2, restart: true, now: after)
        #expect(retry.state == .running && retry.total == 2 && retry.completed == 0)
        await #expect(throws: AgentFailure.invalidCheckpoint) {
            try await store.checkpoint(retry, page: [], state: .succeeded, now: after)
        }
    }

    @Test func replacingALedgerCannotReviveItsPreviousTasks() async throws {
        try await AgentTestLedger.withLedger { _, url in
            let location = try await AgentWorkspace.current(beside: url)
            let jobs = try await AgentTaskStore.open(location)
            let first = try await jobs.claim(key: "batch", fingerprint: "same", total: 0)
            try await jobs.checkpoint(first, page: [], state: .succeeded)
            try await AgentWorkspace.invalidate(beside: url)
            let replacement = try await AgentWorkspace.current(beside: url)
            #expect(replacement.binding != location.binding)
            let next = try await AgentTaskStore.open(replacement)
            let fresh = try await next.claim(key: "batch", fingerprint: "same", total: 0)
            #expect(fresh.state == .running && fresh.id != first.id)
            try jobs.close()
            try next.close()
        }
    }
}
