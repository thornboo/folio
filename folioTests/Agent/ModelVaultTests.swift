import Foundation
import Security
import Testing

@testable import folio

/// Each test owns a different installation marker and Keychain account.
final class ModelFixture: Sendable {
    let file: URL
    let vault: ModelVault
    let item: ModelKeychain

    init() throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        file = root.appending(path: "ledger.sqlite")
        vault = ModelVault(ledger: file)
        item = try ModelKeychain(ledger: file)
    }

    deinit {
        try? item.remove()
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
    }

    @MainActor
    func finish(_ ledger: LedgerSession) {
        let closing = ledger.lock()
        Task {
            await closing.value
            withExtendedLifetime(self) {}
        }
    }

    func add(
        _ address: String = "https://gateway.invalid/v1", model: String = "test", key: String = "fixture-secret",
        wire: ModelWire = .chat
    ) async throws -> ModelPreferences {
        let endpoint = try ModelEndpoint(wire: wire, baseURL: address, model: model)
        let current = try await vault.preferences()
        return try await vault.change(.save(id: nil, endpoint: endpoint, key: key), version: current.version)
    }

    func allow(
        _ original: ModelPreferences, binding: UUID, fields: ModelFields = .counts
    ) async throws -> ModelPreferences {
        let profile = try #require(original.profiles.last)
        let grant = ModelPermission(profileID: profile.id, binding: binding, fields: fields)
        return try await vault.change(.permission(grant), version: original.version)
    }
}

struct ModelVaultTests {
    @Test func onlyAnInstallationMarkerExistsOutsideTheDeviceKeychain() async throws {
        let fixture = try ModelFixture()
        let empty = try await fixture.vault.preferences()
        #expect(empty.profiles.isEmpty && empty.permission == nil)
        let saved = try await fixture.add()
        #expect(saved.profiles.count == 1 && saved.permission == nil)
        let directory = AgentWorkspace.directory(for: fixture.file)
        #expect(try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["ModelDevice"])
        let marker = try String(contentsOf: directory.appending(path: "ModelDevice"), encoding: .utf8)
        #expect(marker == fixture.item.account.uuidString)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: marker,
            kSecAttrService as String: ModelKeychain.service, kSecReturnAttributes as String: true,
            kSecAttrSynchronizable as String: false,
        ]
        var object: CFTypeRef?
        #expect(SecItemCopyMatching(query as CFDictionary, &object) == errSecSuccess)
        let attributes = try #require(object as? [String: Any])
        #expect(
            attributes[kSecAttrAccessible as String] as? String == kSecAttrAccessibleWhenUnlockedThisDeviceOnly
                as String)
        let reopened = try await ModelVault(ledger: fixture.file).preferences()
        #expect(reopened.profiles == saved.profiles)
        #expect(!String(describing: saved).contains("fixture-secret"))
    }

    @Test func endpointChangesRequireAFreshSecretAndInvalidateAnyPriorPermission() async throws {
        let fixture = try ModelFixture()
        let binding = UUID()
        let enabled = try await fixture.allow(fixture.add(), binding: binding)
        let old = try #require(enabled.active(in: binding))
        #expect(enabled.active(in: UUID()) == nil)
        for (wire, address) in [
            (ModelWire.chat, "https://other.invalid/v1"), (.chat, "https://gateway.invalid/team"),
            (.chat, "https://gateway.invalid:9000/v1"), (.messages, "https://gateway.invalid/v1"),
        ] {
            let other = try ModelEndpoint(wire: wire, baseURL: address, model: "new")
            await #expect(throws: RemoteModelError.invalidKey) {
                try await fixture.vault.change(.save(id: old.id, endpoint: other, key: ""), version: enabled.version)
            }
        }
        let same = try ModelEndpoint(wire: .chat, baseURL: old.endpoint.baseURL, model: "new")
        let updated = try await fixture.vault.change(
            .save(id: old.id, endpoint: same, key: ""), version: enabled.version)
        #expect(updated.permission == nil && updated.profiles.first?.id != old.id)
        await #expect(throws: RemoteModelError.changed) {
            try await fixture.vault.change(.permission(enabled.permission), version: enabled.version)
        }
        let removed = try await fixture.vault.change(
            .delete(#require(updated.profiles.first?.id)), version: updated.version)
        #expect(removed.profiles.isEmpty)
        let encoded = try #require(try fixture.item.read())
        #expect(encoded.range(of: Data("fixture-secret".utf8)) == nil)
    }

    @Test func equivalentDestinationAndModelCannotMaskAnotherSavedKey() async throws {
        let fixture = try ModelFixture()
        let first = try await fixture.add()
        let url = "https://GATEWAY.invalid/v1/chat/completions/"
        await #expect(throws: RemoteModelError.duplicate) { try await fixture.add(url, key: "second") }
        let second = try await fixture.add(url, model: "alternate")
        let id = try #require(second.profiles.last?.id)
        let original = try #require(first.profiles.first?.endpoint)
        await #expect(throws: RemoteModelError.duplicate) {
            try await fixture.vault.change(.save(id: id, endpoint: original, key: ""), version: second.version)
        }
        let current = try await fixture.vault.preferences()
        #expect(current.profiles == second.profiles && current.version == second.version)
    }

    @Test func separateProfilesAndRevocationDoNotBroadenConsent() async throws {
        let fixture = try ModelFixture()
        let first = try await fixture.add()
        let binding = UUID()
        let permitted = try await fixture.allow(first, binding: binding)
        let second = try await fixture.add("https://other.invalid", key: "fresh-key")
        #expect(second.profiles.count == 2 && second.active(in: binding) == first.profiles.first)
        for fields: ModelFields in [[], .groups, .init(rawValue: 17), .init(rawValue: .max)] {
            await #expect(throws: RemoteModelError.privacy) {
                try await fixture.allow(second, binding: binding, fields: fields)
            }
        }
        let switched = try await fixture.allow(second, binding: binding, fields: [.counts, .window])
        #expect(switched.active(in: binding) == second.profiles.last)
        #expect(switched.version != permitted.version)
        let revoked = try await fixture.vault.change(.permission(nil), version: switched.version)
        #expect(revoked.active(in: binding) == nil)
        #expect(revoked.profiles == switched.profiles)
    }

    @Test func unknownRequestsConsumeTheMonthlyLimitAndClockRollbackCannotRefillIt() throws {
        let now = Date(timeIntervalSince1970: 1_740_000_000)
        var month = ModelMonth(now: now)
        month.limit = 2
        try month.reserve(at: now)
        try month.reserve(at: now)
        try month.settle(ModelUsage(input: 700, output: 100))
        #expect(month.unknown == 1 && month.input == 700 && month.output == 100)
        #expect(throws: RemoteModelError.limit) { try month.reserve(at: now) }
        let later = now.addingTimeInterval(40 * 86400)
        month.refresh(at: later)
        #expect(month.limit == 2 && month.attempts == 0 && month.unknown == 0)
        month.refresh(at: now)
        #expect(throws: RemoteModelError.limit) { try month.reserve(at: now) }
        try month.reserve(at: later)
        #expect(month.attempts == 1)
    }
}
