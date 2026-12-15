import Foundation

enum WishPriority: String, CaseIterable, Sendable {
    case high, normal, low

    var rank: Int {
        switch self {
        case .high: 0
        case .normal: 1
        case .low: 2
        }
    }
}

enum WishStatus: String, Sendable {
    case watching, saving, paused, achieved, cancelled

    var isOpen: Bool { self == .watching || self == .saving || self == .paused }
}

struct WishDraft: Equatable, Sendable {
    var name: String
    var targetFen: Int64
    var priority: WishPriority = .normal
    var targetDay: String?
    var productURL: String?
    var note: String?
    var coolingUntil: Date?

    func validated() throws -> WishDraft {
        var draft = self
        draft.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !draft.name.isEmpty, draft.name.count <= 80 else { throw WishError.invalidName }
        guard targetFen > 0 else { throw WishError.invalidAmount }
        if let targetDay, CreditCycle.date(targetDay, timeZone: .gmt) == nil { throw WishError.invalidDate }
        if let date = coolingUntil {
            let time = date.timeIntervalSince1970.rounded(.down)
            guard time >= 0, time < 253_402_300_800 else { throw WishError.invalidDate }
            draft.coolingUntil = Date(timeIntervalSince1970: time)
        }
        let text = note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard text.count <= 500 else { throw WishError.longNote }
        draft.note = text.isEmpty ? nil : text
        let link = productURL?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard link.isEmpty || Self.webAddress(link) != nil else { throw WishError.invalidLink }
        draft.productURL = link.isEmpty ? nil : link
        return draft
    }

    static func webAddress(_ link: String) -> URL? {
        guard link.utf8.count <= 2048, let parts = URLComponents(string: link),
            let scheme = parts.scheme?.lowercased(), ["https", "http"].contains(scheme),
            parts.user == nil, parts.password == nil, let host = parts.host, !host.isEmpty
        else { return nil }
        return parts.url
    }
}

struct Wish: Identifiable, Equatable, Sendable {
    struct Change: Identifiable, Equatable, Sendable {
        let id: String
        let date: Date
        let amountFen: Int64
        let purchaseID: String?
    }

    let id: String
    let draft: WishDraft
    let status: WishStatus
    let reservedFen: Int64
    let revision: Int64
    let purchaseID: String?
    let releasedFen: Int64
    let convertedFen: Int64
    let changes: [Change]

    var remainingFen: Int64 { draft.targetFen - reservedFen }
    var funded: Bool { status.isOpen && remainingFen == 0 }

    func cooling(at now: Date) -> Bool {
        status.isOpen && (draft.coolingUntil.map { $0 > now } ?? false)
    }

    var canReceive: Bool { (status == .watching || status == .saving) && remainingFen > 0 }

    /// Manual savings can use known discretionary cash. Automatic suggestions need a confirmed floor.
    func maximumAddition(in plan: CashPlan) -> Int64 {
        guard canReceive, let projection = plan.projection else { return 0 }
        return min(remainingFen, projection.availableToAllocateFen ?? max(0, projection.discretionaryFen))
    }

    static func ordered(_ lhs: Wish, _ rhs: Wish) -> Bool {
        if lhs.draft.priority != rhs.draft.priority { return lhs.draft.priority.rank < rhs.draft.priority.rank }
        let a = lhs.draft.targetDay ?? "9999-12-31"
        let b = rhs.draft.targetDay ?? "9999-12-31"
        return a < b
    }
}

enum WishError: Error, Equatable {
    case invalidName, invalidAmount, invalidDate, invalidLink, longNote, stale, closed, paused
    case overTarget, overReserved, insufficientRoom, noProjection, cooling, invalidPurchase, linked, allocationChanged
    case repaymentUsed
}
