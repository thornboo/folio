import Foundation

/// One actor serializes all Keychain updates for this ledger's device namespace.
/// No cleartext secret is returned to the view or stored in the ledger.
actor ModelVault {
    private struct Credential: Codable {
        let id: UUID
        let wire: ModelWire
        let base: String
        let model: String
        let key: String

        var profile: ModelProfile {
            get throws {
                let endpoint = try ModelEndpoint(wire: wire, baseURL: base, model: model)
                guard ModelEndpoint.validKey(key) else { throw RemoteModelError.storage }
                return ModelProfile(id: id, endpoint: endpoint)
            }
        }
    }

    private struct Records: Codable {
        var version: UUID
        var credentials: [Credential] = []
        var permission: ModelPermission?
        var month: ModelMonth

        var preferences: ModelPreferences {
            get throws {
                let profiles = try credentials.map { try $0.profile }
                return ModelPreferences(version: version, profiles: profiles, permission: permission, month: month)
            }
        }
    }

    private let ledger: URL
    private var item: ModelKeychain?
    private var inFlight: (id: UUID, task: Task<Data, Error>)?

    init(ledger: URL) {
        self.ledger = ledger
    }

    private func load(at date: Date) throws -> Records {
        do {
            if item == nil { item = try ModelKeychain(ledger: ledger) }
            guard let item else { throw RemoteModelError.storage }
            guard let data = try item.read() else {
                return Records(version: item.account, month: ModelMonth(now: date))
            }
            var records = try JSONDecoder().decode(Records.self, from: data)
            records.month.refresh(at: date)
            return records
        } catch {
            throw RemoteModelError.storage
        }
    }

    private func store(_ records: Records) throws {
        guard let item, let data = try? JSONEncoder().encode(records) else { throw RemoteModelError.storage }
        try item.write(data)
    }

    func preferences(now: Date = Date()) throws -> ModelPreferences {
        try load(at: now).preferences
    }

    enum Edit: Sendable {
        case save(id: UUID?, endpoint: ModelEndpoint, key: String)
        case delete(UUID)
        case permission(ModelPermission?)
        case limit(Int)
    }

    func change(_ edit: Edit, version: UUID) throws -> ModelPreferences {
        var records = try load(at: Date())
        guard records.version == version else { throw RemoteModelError.changed }
        switch edit {
        case .save(let id, let endpoint, let key):
            let index = records.credentials.firstIndex { $0.id == id }
            guard id == nil || index != nil else { throw RemoteModelError.changed }
            guard index != nil || records.credentials.count < 8 else { throw RemoteModelError.limit }
            var secret = key
            if key.isEmpty, let index {
                let prior = records.credentials[index]
                let saved = try prior.profile.endpoint
                guard saved.wire == endpoint.wire, saved.url == endpoint.url else {
                    throw RemoteModelError.invalidKey
                }
                secret = prior.key
            }
            guard ModelEndpoint.validKey(secret) else { throw RemoteModelError.invalidKey }
            let new = Credential(
                id: UUID(), wire: endpoint.wire, base: endpoint.baseURL, model: endpoint.model, key: secret)
            if let index {
                records.credentials[index] = new
                if records.permission?.profileID == id { records.permission = nil }
            } else {
                records.credentials.append(new)
            }
        case .delete(let id):
            guard let index = records.credentials.firstIndex(where: { $0.id == id }) else {
                throw RemoteModelError.changed
            }
            records.credentials.remove(at: index)
            if records.permission?.profileID == id { records.permission = nil }
        case .permission(let value):
            if let value {
                guard value.fields.valid, records.credentials.contains(where: { $0.id == value.profileID }) else {
                    throw RemoteModelError.privacy
                }
            }
            records.permission = value
        case .limit(let value):
            guard (1...1000).contains(value) else { throw RemoteModelError.limit }
            records.month.limit = value
        }
        records.version = UUID()
        let result = try records.preferences
        try Task.checkCancellation()
        try store(records)
        inFlight?.task.cancel()
        return result
    }
}
