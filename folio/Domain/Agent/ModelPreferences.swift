import Foundation

/// A ceiling for one destination in one ledger. A preview can only remove
/// fields. There is deliberately no bit for exact amounts, text or identifiers.
struct ModelFields: OptionSet, Codable, Hashable, Sendable {
    let rawValue: UInt8
    static let counts = ModelFields(rawValue: 1)
    static let window = ModelFields(rawValue: 2)
    static let groups = ModelFields(rawValue: 4)
    static let band = ModelFields(rawValue: 8)
    static let allowed: ModelFields = [.counts, .window, .groups, .band]
    var valid: Bool { contains(.counts) && isSubset(of: .allowed) }
}

/// Only this projection may go back to SwiftUI. Keys have no display or read API.
struct ModelProfile: Identifiable, Sendable, Equatable {
    let id: UUID
    let endpoint: ModelEndpoint
}

extension ModelEndpoint {
    /// Check the known DeepSeek route. Elsewhere users select a vision model
    /// on the configured protocol, without any background discovery requests.
    var supportsReceiptImages: Bool {
        guard url.host?.lowercased() == "api.deepseek.com" else { return true }
        guard wire == .chat else { return false }
        return ["deepseek-flash", "deepseek-v4-flash", "deepseek-v4-flash-vision-exp"].contains(model)
    }
}

struct ModelPermission: Codable, Equatable, Sendable {
    let profileID: UUID
    let binding: UUID
    let fields: ModelFields
    /// Saved permissions from earlier versions have no consent for financial topics.
    var allowsFinancialTopics: Bool? = nil
    /// Neither a ledger grant nor permission to rank alerts includes question keywords.
    var allowsQuestionTopics: Bool? = nil
    /// Never infer this from a prior grant. Each selected batch also requires its own confirmation.
    var allowsReceiptImages: Bool? = nil
    /// Prior review and reminder grants do not cover balance discrepancies.
    var allowsBalanceTopics: Bool? = nil
}

struct ModelPreferences: Sendable {
    let version: UUID
    let profiles: [ModelProfile]
    let permission: ModelPermission?
    let month: ModelMonth

    func active(in binding: UUID) -> ModelProfile? {
        guard let permission, permission.binding == binding, permission.fields.valid else { return nil }
        return profiles.first { $0.id == permission.profileID }
    }
}

/// A request limit is enforceable without trusting a provider's tokenizer or pricing.
/// Reserve before dispatch. A timeout or interruption still counts as an attempt.
struct ModelMonth: Codable, Sendable, Equatable {
    let period: Int
    var limit = 30
    var attempts = 0
    var measured = 0
    var input = 0
    var output = 0
    var unknown: Int { attempts - measured }

    var remainingRequests: Int {
        guard (1...1000).contains(limit), (0...limit).contains(attempts) else { return 0 }
        return limit - attempts
    }

    init(now: Date) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600) ?? .gmt
        period = calendar.component(.year, from: now) * 100 + calendar.component(.month, from: now)
    }

    mutating func refresh(at now: Date) {
        var current = ModelMonth(now: now)
        if current.period > period {
            current.limit = limit
            self = current
        }
    }

    mutating func reserve(at now: Date) throws {
        guard ModelMonth(now: now).period == period, (1...1000).contains(limit),
            (0..<limit).contains(attempts)
        else { throw RemoteModelError.limit }
        attempts += 1
    }

    mutating func settle(_ usage: ModelUsage) throws {
        guard measured < attempts, (0...Int(Int32.max)).contains(usage.input),
            (0...Int(Int32.max)).contains(usage.output), input >= 0, output >= 0,
            input <= .max - usage.input, output <= .max - usage.output
        else { throw RemoteModelError.invalidReply }
        measured += 1
        input += usage.input
        output += usage.output
    }
}
