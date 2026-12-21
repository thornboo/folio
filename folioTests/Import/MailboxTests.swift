import Foundation
import Security
import Testing

@testable import folio

struct MailboxTests {
    private final class Resources: NSObject {}

    private func fixture() throws -> Data {
        let url = try #require(Bundle(for: Resources.self).url(forResource: "05-bill", withExtension: "eml"))
        return try Data(contentsOf: url)
    }

    @Test func verificationAndDeviceKeychainKeepPasswordsOutOfProfiles() async throws {
        let binding = UUID()
        let item = DeviceKeychainItem(
            service: MailboxService.serviceName, account: binding, unavailable: MailboxError.storage)
        defer { try? item.remove() }
        let bytes = try fixture()
        let service = MailboxService(binding: binding) { account in
            ExampleIMAPStream(message: bytes, rejectLogin: account.host == "denied.example.invalid")
        }
        let qq = try MailboxAccount(provider: .qq, login: "demo@qq.com")
        let netEase = try MailboxAccount(provider: .netEase, login: "demo@163.com", sender: "bills@example.invalid")
        let custom = try MailboxAccount(provider: .custom, login: "demo", host: "imap.example.invalid", port: 1993)
        #expect(
            qq.host == "imap.qq.com" && netEase.host == "imap.163.com" && netEase.port == 993 && custom.port == 1993)
        for account in [qq, netEase, custom] { try await service.save(account, secret: "fixture-only-secret") }
        let reopened = MailboxService(binding: binding) { _ in ExampleIMAPStream(message: bytes) }
        let accounts = try await reopened.accounts()
        #expect(accounts == [qq, netEase, custom] && !String(describing: accounts).contains("fixture-only-secret"))
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: binding.uuidString,
            kSecAttrService as String: MailboxService.serviceName, kSecReturnAttributes as String: true,
            kSecAttrSynchronizable as String: false,
        ]
        var result: CFTypeRef?
        #expect(SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess)
        let attrs = try #require(result as? [String: Any])
        #expect(
            attrs[kSecAttrAccessible as String] as? String == kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
        let bad = try MailboxAccount(provider: .custom, login: "demo", host: "denied.example.invalid")
        await #expect(throws: MailboxError.password) { try await service.save(bad, secret: "", replacing: custom) }
        await #expect(throws: MailboxError.login) { try await service.save(bad, secret: "rejected", replacing: custom) }
        #expect(try await reopened.accounts() == accounts)
        let candidates = try await reopened.search(netEase)
        let coffee = try #require(candidates.messages.first { $0.id == 41 })
        let bill = try await reopened.read(coffee)
        #expect(bill.documents.map(\.source) == [.alipay, .bank] && bill.parts.first?.summary?.totalFen == 128_000)
        let narrower = try MailboxAccount(
            provider: .netEase, login: netEase.login, keyword: "信用卡账单", sender: netEase.sender)
        try await reopened.save(narrower, secret: "", replacing: netEase)
        #expect(try await reopened.search(narrower).messages.map(\.id) == [42])
        await #expect(throws: MailboxError.stale) { try await reopened.read(coffee) }
        for account in try await reopened.accounts() { try await reopened.remove(account) }
        #expect(try item.read() == nil)
        await #expect(throws: MailboxError.stale) { try await reopened.read(coffee) }
    }

    @Test func serverOvermatchesButOnlyChosenMessageCanBeRead() async throws {
        let bytes = try fixture()
        let stream = ExampleIMAPStream(message: bytes)
        let client = IMAPClient(stream: stream)
        defer { stream.close() }
        let account = try MailboxAccount(provider: .netEase, login: "demo@163.com", sender: "bills@example.invalid")
        try await client.open(account, secret: "test-\"quoted\"-\\-password")
        let results = try await client.search(account)
        #expect(results.examined == 3 && results.messages.map(\.id) == [42, 41])
        #expect(await stream.commands() == ["CAPABILITY", "LOGIN", "ID", "EXAMINE", "UID SEARCH", "UID FETCH HEADERS"])
        let chosen = try #require(results.messages.first)
        #expect(chosen.date != nil)
        let summary = try await client.read(chosen, account: account)
        #expect(summary.documents.isEmpty && summary.parts.first?.summary?.totalFen == 36_000)
        await client.logout()
        #expect(await stream.commands().suffix(2) == ["UID FETCH BODY", "LOGOUT"])
        let changed = ExampleIMAPStream(message: bytes, validity: 99)
        defer { changed.close() }
        let fresh = IMAPClient(stream: changed)
        try await fresh.open(account, secret: "example")
        await #expect(throws: MailboxError.stale) { try await fresh.read(chosen, account: account) }
        #expect(await !changed.commands().contains("UID FETCH BODY"))
    }

    @Test func incrementalPagesRestartOnUIDChangeAndSkipAlreadyExaminedHeaders() async throws {
        let bytes = try fixture()
        var messages = Dictionary(uniqueKeysWithValues: (1...11).map { ($0, bytes) })
        messages[12] = Data("From: bills@example.invalid\r\nSubject: 账单验证码\r\n\r\n".utf8)
        let stream = ExampleIMAPStream(messages: messages)
        defer { stream.close() }
        let client = IMAPClient(stream: stream)
        let account = try MailboxAccount(provider: .qq, login: "demo@qq.com", sender: "bills@example.invalid")
        try await client.open(account, secret: "offline")
        let first = try await client.page(account, validity: 72, after: .max)
        #expect(first.validity == 73 && first.hasMore && first.scannedThrough == 10)
        #expect(first.messages.map(\.id) == Array(UInt32(1)...10))
        let next = try await client.page(account, validity: first.validity, after: first.scannedThrough)
        #expect(!next.hasMore && next.messages.map(\.id) == [11] && next.scannedThrough == 12)
        let idle = try await client.page(account, validity: next.validity, after: next.scannedThrough)
        #expect(idle.messages.isEmpty && idle.scannedThrough == 12)
        #expect(await stream.commands().filter { $0 == "UID FETCH HEADERS" }.count == 2)
        let selected = try await client.candidate(account, validity: 73, uid: 11)
        #expect(selected == next.messages.first)
        await #expect(throws: MailboxError.stale) { try await client.candidate(account, validity: 73, uid: 12) }
        await #expect(throws: MailboxError.stale) { try await client.candidate(account, validity: 72, uid: 11) }
        #expect(await !stream.commands().contains("UID FETCH BODY"))
    }

    @Test func untrustedInputCannotExpandScopeOrInjectCommands() async throws {
        let account = try MailboxAccount(provider: .qq, login: "demo@qq.com", sender: "bills@example.invalid")
        #expect(!account.matches(subject: "账单", from: "bills@example.invalid <fake@example.invalid>"))
        #expect(!account.matches(subject: "账单验证码", from: "bills@example.invalid"))
        #expect(throws: MailboxError.filter) {
            try MailboxAccount(provider: .qq, login: account.login, keyword: "账单\r\nALL")
        }
        #expect(throws: MailboxError.server) {
            try MailboxAccount(provider: .custom, login: "demo", host: "imap://example.invalid/")
        }
        let stream = ExampleIMAPStream(message: try fixture())
        defer { stream.close() }
        let client = IMAPClient(stream: stream)
        await #expect(throws: MailboxError.password) { try await client.open(account, secret: "bad\r\nNOOP") }
        #expect(await stream.commands().isEmpty)
    }
}
