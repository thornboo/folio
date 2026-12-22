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
    private var inFlight: Task<Data, Error>?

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
            guard index != nil || records.credentials.count < 8 else { throw RemoteModelError.profileLimit }
            for saved in records.credentials
            where saved.id != id && saved.wire == endpoint.wire
                && saved.model == endpoint.model
            {
                guard try saved.profile.endpoint.url != endpoint.url else { throw RemoteModelError.duplicate }
            }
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
                guard value.fields.valid, let saved = records.credentials.first(where: { $0.id == value.profileID })
                else { throw RemoteModelError.privacy }
                if value.allowsReceiptImages == true, try !saved.profile.endpoint.supportsReceiptImages {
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
        inFlight?.cancel()
        return result
    }

    /// Probe and example requests require no ledger grant, so neither may carry
    /// real ledger data. Check this before metering or sending.
    static func permits(
        _ prompt: ModelPrompt, for purpose: ModelPreview.Purpose, profileID: UUID, permission: ModelPermission?
    ) -> Bool {
        switch purpose {
        case .connection:
            return prompt.goal == nil
        case .example:
            return prompt.isExample
        case .ledger(_, let binding, _), .analysis(_, let binding, _), .question(_, let binding),
            .balance(_, let binding):
            guard let permission, permission.binding == binding, permission.profileID == profileID,
                permission.fields.valid
            else { return false }
            if case .question = purpose {
                return permission.allowsQuestionTopics == true && prompt.canClassifyQuestion
            }
            if case .analysis = purpose {
                return permission.allowsFinancialTopics == true && prompt.canRankSignals
            }
            if case .balance = purpose {
                return permission.allowsBalanceTopics == true && prompt.canRankBalances
            }
            return !prompt.isExample && (prompt.goal == .reconcile || prompt.goal == .spending)
                && prompt.fields.valid && prompt.fields.isSubset(of: permission.fields)
        }
    }

    func exchange(
        _ consent: ModelConsent, via transport: any ModelTransport,
        validate: @MainActor @Sendable () throws -> Void
    ) async throws -> ModelResult {
        let item = try await consent.consume()
        let answer = try await metered(profile: item.profile, version: item.version, via: transport, validate: validate)
        {
            permission, key in
            guard Self.permits(item.prompt, for: item.purpose, profileID: item.profile.id, permission: permission)
            else { throw RemoteModelError.privacy }
            return try ModelCodec.request(endpoint: item.profile.endpoint, key: key, query: item.prompt.query)
        }
        return try ModelResult(choices: item.prompt.selected(by: answer.text), usage: answer.usage)
    }

    /// Image consent cannot be used for probes, suggestions or free-form text.
    /// Check the stored grant anew between images, even in the same batch.
    func recognize(
        _ consent: ReceiptConsent, via transport: any ModelTransport,
        validate: @MainActor @Sendable () throws -> Void
    ) async throws -> ReceiptReading {
        let jpeg = try await consent.consume()
        let answer = try await metered(
            profile: consent.profile, version: consent.version, via: transport, validate: validate
        ) { permission, key in
            guard let permission, permission.fields.valid, permission.profileID == consent.profile.id,
                permission.binding == consent.binding, permission.allowsReceiptImages == true
            else { throw RemoteModelError.privacy }
            return try ModelCodec.receipt(endpoint: consent.profile.endpoint, key: key, jpeg: jpeg)
        }
        do { return try ReceiptReading.decode(answer.text) } catch { throw RemoteModelError.invalidReply }
    }

    /// All profiles and request types share the same device meter. Uncertain
    /// attempts stay counted across a restart, an edit or a backup restore.
    private func metered(
        profile: ModelProfile, version: UUID, via transport: any ModelTransport,
        validate: @MainActor @Sendable () throws -> Void,
        build: (ModelPermission?, String) throws -> URLRequest
    ) async throws -> ModelAnswer {
        try await validate()
        guard inFlight == nil else { throw RemoteModelError.busy }
        let now = Date()
        var records = try load(at: now)
        guard version == records.version,
            let credential = records.credentials.first(where: { $0.id == profile.id }),
            try credential.profile == profile
        else { throw RemoteModelError.changed }
        let request = try build(records.permission, credential.key)
        try Task.checkCancellation()
        try records.month.reserve(at: now)
        try store(records)
        let period = records.month.period
        // The protected write can block. Recheck the foreground scope immediately
        // before transfer and discard a ticket revoked while waiting.
        try await validate()
        guard inFlight == nil, try load(at: Date()).version == version else { throw RemoteModelError.changed }
        try Task.checkCancellation()
        let task = Task {
            try Task.checkCancellation()
            return try await transport.send(request)
        }
        inFlight = task
        defer { inFlight = nil }
        let data = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
        let answer = try ModelCodec.decode(data, wire: profile.endpoint.wire)
        var latest = try load(at: Date())
        if let usage = answer.usage, latest.month.period == period {
            try latest.month.settle(usage)
            try store(latest)
        }
        try Task.checkCancellation()
        guard version == latest.version, !task.isCancelled else { throw RemoteModelError.changed }
        try await validate()
        return answer
    }
}
