import Foundation

/// The only layer that can pair an endpoint with its secret. A UI receives
/// accounts, transient candidates and parsed bills, never a saved password.
actor MailboxService {
    typealias Factory = @Sendable (MailboxAccount) throws -> any IMAPStream
    static let serviceName = "com.thornboo.folio.mailboxes.v1"

    private struct Credential: Codable, Sendable {
        let account: MailboxAccount
        let secret: String
    }

    nonisolated let binding: UUID?
    nonisolated var isExample: Bool { binding == nil }
    private let item: DeviceKeychainItem<MailboxError>?
    private let factory: Factory
    #if DEBUG
        private let exampleID = UUID()
    #endif
    private var active: (id: UUID, stream: any IMAPStream)?
    private var invalidated = false

    init(binding: UUID, factory: @escaping Factory = { try IMAPTLSStream(host: $0.host, port: $0.port) }) {
        self.binding = binding
        self.item = .init(service: Self.serviceName, account: binding, unavailable: .storage)
        self.factory = factory
    }

    #if DEBUG
        /// Demo sessions have no Keychain item and no route to a live socket.
        private init() {
            binding = nil
            item = nil
            factory = { _ in try Self.exampleStream() }
        }

        static func example() -> MailboxService { MailboxService() }

        static func exampleStream() throws -> ExampleIMAPStream {
            guard let url = Bundle.main.url(forResource: "05-bill", withExtension: "eml") else {
                throw MailboxError.storage
            }
            return ExampleIMAPStream(message: try Data(contentsOf: url))
        }

    #endif

    private func credentials() throws -> [Credential] {
        try Task.checkCancellation()
        guard !invalidated else { throw MailboxError.stale }
        guard let item else {
            #if DEBUG
                let account = try MailboxAccount(
                    id: exampleID, provider: .custom,
                    login: "demo@example.invalid", host: "imap.example.invalid", sender: "bills@example.invalid")
                return [Credential(account: account, secret: "offline-demo")]
            #else
                throw MailboxError.stale
            #endif
        }
        guard let data = try item.read() else { return [] }
        guard let records = try? JSONDecoder().decode([Credential].self, from: data),
            Set(records.map(\.account.id)).count == records.count
        else { throw MailboxError.storage }
        for record in records { try record.account.validate() }
        return records
    }

    func accounts() throws -> [MailboxAccount] { try credentials().map(\.account) }

    /// Check the exact saved revision again inside the posting transaction.
    nonisolated static func contains(_ account: MailboxAccount, binding: UUID) throws -> Bool {
        let item = DeviceKeychainItem(service: serviceName, account: binding, unavailable: MailboxError.storage)
        guard let data = try item.read() else { return false }
        return try JSONDecoder().decode([Credential].self, from: data).contains { $0.account == account }
    }

    /// A verified edit takes effect atomically. Failed login leaves the old
    /// endpoint and credential intact. Filter edits can keep the same secret.
    func save(_ account: MailboxAccount, secret: String, replacing old: MailboxAccount? = nil) async throws {
        guard let item else { throw MailboxError.stale }
        var records = try credentials()
        var password = secret
        if let old {
            guard let previous = records.first(where: { $0.account == old }), account.id != old.id else {
                throw MailboxError.stale
            }
            if password.isEmpty, account.sameLogin(as: old) { password = previous.secret }
        }
        guard !password.isEmpty else { throw MailboxError.password }
        guard
            !records.contains(where: {
                let saved = $0.account
                return saved.id == account.id
                    || (saved.id != old?.id && saved.host == account.host
                        && saved.port == account.port && saved.login.lowercased() == account.login.lowercased())
            })
        else { throw MailboxError.duplicate }
        let credential = Credential(account: account, secret: password)
        let initial = records.map(\.account)
        try await connected(credential) { _ in () }
        guard try accounts() == initial else { throw MailboxError.stale }
        if let index = records.firstIndex(where: { $0.account == old }) {
            records[index] = credential
        } else {
            records.append(credential)
        }
        try item.write(JSONEncoder().encode(records))
    }

    func remove(_ account: MailboxAccount) throws {
        guard let item else { throw MailboxError.stale }
        var records = try credentials()
        guard let index = records.firstIndex(where: { $0.account == account }) else { throw MailboxError.stale }
        cancel()
        records.remove(at: index)
        if records.isEmpty { try item.remove() } else { try item.write(JSONEncoder().encode(records)) }
    }

    func search(_ account: MailboxAccount) async throws -> MailboxSearch {
        guard let credential = try credentials().first(where: { $0.account == account }) else {
            throw MailboxError.stale
        }
        return try await connected(credential) { try await $0.search(account) }
    }

    func page(_ account: MailboxAccount, track: MailboxTrack, today: Date) async throws -> MailboxPage {
        guard !isExample, !account.sender.isEmpty, track.enabled,
            let credential = try credentials().first(where: { $0.account == account })
        else { throw MailboxError.stale }
        return try await connected(credential) {
            try await $0.page(account, validity: track.validity, after: track.cursor, today: today)
        }
    }

    struct Delivery: Sendable {
        let account: MailboxAccount
        let message: MailboxCandidate
        let bill: MailBill

        fileprivate init(_ account: MailboxAccount, _ message: MailboxCandidate, _ bill: MailBill) {
            self.account = account
            self.message = message
            self.bill = bill
        }
    }

    func resolve(_ item: MailQueueItem) async throws -> Delivery {
        guard !isExample, let credential = try credentials().first(where: { $0.account.id == item.accountID }),
            !credential.account.sender.isEmpty
        else { throw MailboxError.stale }
        let account = credential.account
        return try await connected(credential) { client in
            let message = try await client.candidate(account, validity: item.validity, uid: item.uid)
            guard MailQueueItem.digest(message) == item.fingerprint else { throw MailboxError.stale }
            return try await Delivery(account, message, client.read(message, account: account))
        }
    }

    func read(_ message: MailboxCandidate) async throws -> MailBill {
        guard message.readable else { throw MailboxError.limit }
        guard let credential = try credentials().first(where: { $0.account.id == message.accountID }) else {
            throw MailboxError.stale
        }
        return try await connected(credential) { try await $0.read(message, account: credential.account) }
    }

    func cancel() {
        active?.stream.close()
        active = nil
    }

    func invalidate(forget: Bool = false) throws {
        invalidated = true
        cancel()
        if forget { try item?.remove() }
    }

    private func connected<Value: Sendable>(
        _ credential: Credential, perform: @Sendable (IMAPClient) async throws -> Value
    ) async throws -> Value {
        guard active == nil else { throw MailboxError.busy }
        try credential.account.validate()
        let token = UUID()
        let stream = try factory(credential.account)
        active = (token, stream)
        defer {
            stream.close()
            if active?.id == token { active = nil }
        }
        let client = IMAPClient(stream: stream)
        let response = try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await client.open(credential.account, secret: credential.secret)
            try Task.checkCancellation()
            let result = try await perform(client)
            await client.logout()
            try Task.checkCancellation()
            return result
        } onCancel: {
            stream.close()
        }
        guard active?.id == token, !invalidated else { throw MailboxError.stale }
        return response
    }
}
