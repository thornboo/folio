import Foundation
import Testing

@testable import folio

@MainActor
struct AppLockTests {
    private final class Device {
        var accepted = true
        var attempts = 0
        var duringPrompt: (() async -> Void)?

        func authenticate() async -> Bool {
            attempts += 1
            await duringPrompt?()
            return accepted
        }
    }

    @Test func enableDisableAndInterruptedAuthenticationRequireFreshApproval() async throws {
        let name = "folio.tests." + UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: name))
        defer { prefs.removePersistentDomain(forName: name) }
        let device = Device()
        let lock = AppLock(preferences: prefs) { _, _ in await device.authenticate() }
        #expect(!lock.enabled && !lock.isLocked)
        device.accepted = false
        await lock.setEnabled(true)
        #expect(!lock.enabled && lock.message != nil)
        device.accepted = true
        await lock.setEnabled(true)
        #expect(lock.enabled && !lock.isLocked)
        lock.relock()
        device.duringPrompt = {
            // Simulate a second tap, then leaving the app before the original callback.
            #expect(await lock.unlock() == false)
            lock.relock()
        }
        #expect(await lock.unlock() == false)
        device.duringPrompt = nil
        #expect(lock.isLocked && !lock.verifying && device.attempts == 3)
        await lock.setEnabled(false)
        #expect(lock.enabled)
        #expect(await lock.unlock())
        device.accepted = false
        await lock.setEnabled(false)
        #expect(lock.enabled && AppLock(preferences: prefs).isLocked)
        device.accepted = true
        await lock.setEnabled(false)
        #expect(!AppLock(preferences: prefs).isLocked)
    }

    @Test func coldLaunchCannotOpenTheLedgerThroughSecondaryRoutes() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "ledger.sqlite")
        let initial = LedgerSession(file: file, challenge: { _, _ in true })
        await initial.load()
        try await initial.save { store in
            try await store.addAccount(name: "测试卡", kind: .bank, openingFen: 500_000)
        }
        let prewarmed = LedgerSession(file: file, preferences: initial.preferences)
        #expect(!prewarmed.appLock.enabled)
        await initial.appLock.setEnabled(true)
        await initial.lock().value
        #expect(try prewarmed.noticeWorkspace() == nil && prewarmed.appLock.isLocked)
        let practice = LedgerSession(practice: try await AgentDemo.practice(), preferences: initial.preferences)
        await practice.load()
        guard case .ready = practice.state else {
            Issue.record("The isolated exercise requested its own unlock")
            return
        }
        await practice.lock().value
        let device = Device()
        let session = LedgerSession(
            file: file, preferences: initial.preferences,
            challenge: { _, _ in
                await device.authenticate()
            })
        #expect(session.appLock.isLocked)
        #expect(try AgentWorkspace.existing(beside: file) != nil)
        await session.load()
        #expect(try session.noticeWorkspace() == nil)
        #expect(await session.refreshMailInBackground() == false)
        await #expect(throws: ShortcutFailure.unavailable) { try await session.openShortcut(.overview) }
        await #expect(throws: BackupError.stale) { _ = try await session.exportBackup(password: UUID().uuidString) }
        #expect(session.shortcut == nil && device.attempts == 0)
        device.accepted = false
        await session.unlockApp()
        #expect(session.appLock.isLocked)
        device.accepted = true
        await session.unlockApp()
        guard case .ready(let snapshot) = session.state else {
            Issue.record("Expected an unlocked ledger")
            return
        }
        #expect(snapshot.cashFen == 500_000 && !session.appLock.isLocked)
        #expect(try session.noticeWorkspace() != nil)
        await session.lock().value
    }

    @Test func overlappingSaveIsRejectedAndLockRetiresAnOldRefresh() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let session = LedgerSession(file: folder.appending(path: "ledger.sqlite"), challenge: { _, _ in true })
        await session.load()
        await session.appLock.setEnabled(true)
        try await session.save { store in
            #expect(session.manualDraftWorkspace != nil)
            try await store.addAccount(name: "工资卡", kind: .bank, openingFen: 800_000)
            await #expect(throws: LedgerError.busy) {
                try await session.save { _ in Issue.record("A second write was admitted") }
            }
            session.enterBackground()
            #expect(session.manualDraftWorkspace == nil)
        }
        await session.load()
        guard case .locked = session.state else {
            Issue.record("Old refresh crossed the lock")
            return
        }
        await session.unlockApp()
        guard case .ready(let reopened) = session.state else {
            Issue.record("Reopening failed")
            return
        }
        #expect(reopened.cashFen == 800_000 && reopened.accounts.count == 1 && !session.saving)
        await session.lock().value
    }
}
