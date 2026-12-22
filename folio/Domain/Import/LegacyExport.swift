import Foundation

/// A personal ledger is not a payment provider. Its local IDs must never
/// authorize automatic posting or be treated as bank transaction numbers.
enum LegacyProvider: String, Sendable, CaseIterable, Identifiable {
    case iCost = "icost"
    case shark
    var id: String { rawValue }
    var title: String { self == .iCost ? "iCost" : "鲨鱼记账" }
}

struct LegacyRow: Identifiable, Sendable, Equatable {
    let row: Int
    let date: Date
    let dateOnly: Bool
    let kind: EntryKind
    let amountFen: Int64
    var account: String?
    var destination: String?
    var category: String?
    var subcategory: String?
    var merchant: String?
    var memo: String?
    var channel: String?
    var book: String?
    var project: String?
    var tags: [String] = []
    /// A digest in the exporting app's namespace, never the original number.
    var externalID: String?
    var id: Int { row }
    var day: String { BusinessDay.local(date) }
    var seconds: Int64 { Int64(date.timeIntervalSince1970) }
}

struct LegacyExport: Sendable {
    struct Skipped: Identifiable, Sendable, Equatable {
        let row: Int
        let reason: String
        var id: Int { row }
    }
    let provider: LegacyProvider
    let rows: [LegacyRow]
    let skipped: [Skipped]
    var warnings: [String] = []
}
