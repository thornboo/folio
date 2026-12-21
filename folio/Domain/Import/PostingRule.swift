import Foundation

enum PostingInput: String, CaseIterable, Codable, Sendable {
    case both = "截图和文件"
    case images = "仅截图"
    case statements = "仅文件"
    case notices = "仅支付通知"

    func accepts(photos: Bool) -> Bool { self == .both || self == (photos ? .images : .statements) }
}

struct PostingDraft: Codable, Equatable, Sendable {
    var provider: StatementSource
    var accountID: String
    var merchant: String?
    var input: PostingInput
    var singleFen: Int64
    var dailyFen: Int64
    var monthlyFen: Int64
    var days: Int?
    // Older image and file grants have no notification permission.
    var includeNotices: Bool? = nil

    var acceptsNotices: Bool { input == .notices || includeNotices == true }

    static func supportsNotices(provider: StatementSource, account: AccountKind) -> Bool {
        provider != .bank && (account == .bank || account == .creditCard)
    }

    var inputLabel: String {
        guard includeNotices == true else { return input.rawValue }
        switch input {
        case .both: return "截图、文件和支付通知"
        case .images: return "截图和支付通知"
        case .statements: return "文件和支付通知"
        case .notices: return input.rawValue
        }
    }

    // Usage follows the scope, even across edits, pauses and renewals.
    var id: String {
        StatementValues.digest(["posting-v1", provider.rawValue, accountID, merchant ?? ""])
    }

    var valid: Bool {
        !accountID.isEmpty && singleFen > 0 && dailyFen >= singleFen && monthlyFen >= dailyFen
            && (!acceptsNotices || provider != .bank)
            && (days.map { [30, 90, 365].contains($0) } ?? true)
            && (merchant.map { RuleSource.identified($0, provider: provider) } ?? true)
    }

    func overlaps(_ other: Self) -> Bool {
        provider == other.provider && accountID == other.accountID
            && (merchant == nil || other.merchant == nil || merchant == other.merchant)
    }
}

struct StandingRule: Identifiable, Codable, Equatable, Sendable {
    let draft: PostingDraft
    let accountName: String
    let generation: UUID
    let granted: Int64
    var enabled: Bool

    var id: String { draft.id }
    var expires: Int64? { draft.days.map { granted + Int64($0) * 86400 } }

    func active(at now: Int64) -> Bool {
        enabled && now >= granted && now < (expires ?? .max)
    }

    func accepts(received: Int64, photos: Bool, now: Int64) -> Bool {
        active(at: now) && draft.input.accepts(photos: photos) && received > granted && received <= now
    }
}

enum PostingStatus: String {
    case active = "已启用"
    case paused = "已停用"
    case expired = "已到期"
    case unavailable = "账户不可用"
    case clock = "请核对设备时间"
}

struct PostingUsage: Sendable {
    var todayFen: Int64 = 0
    var monthFen: Int64 = 0

    /// Calendar days for standing limits use UTC+8, like category rule cycles.
    static func startOfDay(_ seconds: Int64) -> Int64 {
        (seconds + 28800) / 86400 * 86400 - 28800
    }

    mutating func reserve(_ amount: Int64, under draft: PostingDraft) -> ImportReason? {
        guard amount > 0, amount <= draft.singleFen else { return .postingSingle }
        guard amount <= draft.dailyFen - todayFen else { return .postingDaily }
        guard amount <= draft.monthlyFen - monthFen else { return .postingMonthly }
        todayFen += amount
        monthFen += amount
        return nil
    }
}

/// Only live, confirmed expense links on the same account and platform count.
/// A pending first visit becomes evidence once the user confirms the expense.
struct FamiliarMerchants: Sendable {
    static let defaultScope = StatementValues.digest([""])
    private var names = [String: Set<String>]()

    init(entries: [LedgerEntry], evidence: [ImportEvidence]) {
        let owned = Dictionary(
            uniqueKeysWithValues: entries.filter {
                $0.kind == .expense && !$0.isReversed && !$0.historical
            }.map { ($0.id, $0) })
        for event in evidence where event.state == "accepted" && !event.undone {
            guard event.scope == Self.defaultScope || event.notice?.confirmed == true else { continue }
            let line = event.line
            guard let id = event.transactionID, let entry = owned[id], event.createdEntry, event.hasActiveEntry,
                entry.amountFen == line.amountFen, event.conflictsWith == nil, !line.dateOnly,
                line.kind.ordinary == .expense, line.direction == .outgoing, line.externalID != nil,
                line.identifiedMerchant, RuleSource.identified(line.merchant, provider: event.source)
            else { continue }
            names[event.source.rawValue + ":" + entry.draft.accountID, default: []].insert(line.merchant)
        }
    }

    func shops(_ provider: StatementSource, _ account: String) -> Set<String> {
        names[provider.rawValue + ":" + account] ?? []
    }
}

struct PostingBook: Sendable {
    let scope: RuleScope
    let policy: PostingPolicy
    let accounts: [ImportAccount]
    let familiar: FamiliarMerchants
    let history: PostingHistory
    let now: Int64
    let trusted: Bool
    var rules: [StandingRule] { policy.rules }

    func status(_ rule: StandingRule) -> PostingStatus {
        guard rule.enabled else { return .paused }
        guard trusted, now >= rule.granted else { return .clock }
        guard rule.active(at: now) else { return .expired }
        guard let account = accounts.first(where: { $0.id == rule.draft.accountID && $0.name == rule.accountName }),
            !rule.draft.acceptsNotices
                || PostingDraft.supportsNotices(provider: rule.draft.provider, account: account.kind)
        else { return .unavailable }
        return .active
    }

    func merchants(provider: StatementSource, accountID: String) -> [String] {
        familiar.shops(provider, accountID).sorted()
    }

    func conflicts(with draft: PostingDraft) -> Bool {
        rules.contains { $0.id != draft.id && $0.active(at: now) && $0.draft.overlaps(draft) }
    }

    func usage(for rule: StandingRule) -> PostingUsage { history.usage[rule.id] ?? PostingUsage() }
}
