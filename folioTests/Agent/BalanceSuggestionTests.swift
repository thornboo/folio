import Foundation
import Testing

@testable import folio

struct BalanceSuggestionTests {
    private let now = Date(timeIntervalSince1970: 1_750_000_000)

    private func event(
        _ id: String, _ amount: Int64, seconds: TimeInterval = -60, source: StatementSource = .alipay,
        order: String? = nil, entry: String? = nil, prior: Int64? = nil, refund: Bool = false
    ) -> ImportEvidence {
        let line = StatementLine(
            id: id, row: 1, kind: refund ? .refund : .payment, direction: refund ? .incoming : .outgoing,
            amountFen: amount, date: now.addingTimeInterval(seconds), dateOnly: false, merchant: "早餐店",
            method: "账户", category: nil, externalID: order ?? id, reason: nil, identifiedMerchant: true)
        return ImportEvidence(
            batchID: "batch", source: source, scope: "scope", line: line, accountID: "a",
            reason: prior == nil ? .manual : .conflict, conflictsWith: nil, acceptedVersionFen: prior,
            linkID: entry, transactionID: entry, createdEntry: entry != nil, hasActiveEntry: entry != nil,
            state: entry == nil ? "pending" : "accepted", undone: false)
    }

    private func suggestions(
        _ delta: Int64, _ pending: [ImportEvidence], kind: AccountKind = .bank,
        entries: [LedgerEntry] = [], links: [String: [ImportEvidence]] = [:]
    ) -> [BalanceSuggestion] {
        let account = BalanceAccount(
            id: "a", name: "账户", kind: kind, ledgerFen: 1000, heldFen: 0,
            openingDay: BusinessDay.local(now.addingTimeInterval(-3600)), openingThrough: nil)
        return BalanceSuggestion.candidates(
            account: account, differenceFen: delta, since: now.addingTimeInterval(-3600), asOf: now,
            entries: entries, inbox: .init(pending: pending, batches: [], linked: links, now: now))
    }

    @Test func signsCutoffsAndIndependentSources() {
        let pending = [
            event("coffee", 300), event("bank", 300, source: .bank), event("bread", 200),
            event("future", 500, seconds: 1), event("old", 500, seconds: -3600), event("refund", 100, refund: true),
        ]
        let pair = suggestions(-500, pending)
        #expect(pair.map(\.kind) == [.combination])
        #expect(pair.first?.evidenceIDs == ["bread", "coffee"])
        let card = suggestions(500, Array(pending.reversed()), kind: .creditCard)
        #expect(card.map(\.id) == pair.map(\.id))
        #expect(suggestions(-300, pending).map(\.kind) == [.missing])
        #expect(suggestions(-600, pending).isEmpty)
        #expect(suggestions(-100, pending, kind: .payLater).first?.evidenceIDs == ["refund"])
        #expect(suggestions(-100, pending).isEmpty)
        #expect(suggestions(.min, pending).isEmpty)
    }

    @Test func revisedOrderAndDuplicateNeedIndependentProof() {
        func purchase(_ id: String, reversed: Bool = false, historical: Bool = false) -> LedgerEntry {
            LedgerEntry(
                id: id, draft: .init(kind: .expense, amountFen: 500, accountID: "a", memo: "早餐店"),
                accountName: "账户", destinationName: nil, occurredAt: now, businessDay: BusinessDay.local(now),
                reversedAt: reversed ? now : nil, statementID: nil, linkedBill: nil, originalExpenseID: nil,
                refundedFen: 0, historical: historical)
        }
        let entries = [
            purchase("one"), purchase("two"), purchase("void", reversed: true), purchase("old", historical: true),
        ]
        var links = ["one": [event("original", 500, entry: "one")]]
        #expect(suggestions(500, [], entries: entries, links: links).first?.entryIDs == ["one", "two"])
        links["two"] = [event("independent", 500, entry: "two")]
        #expect(suggestions(500, [], entries: entries, links: links).isEmpty)
        let change = event("revision", 800, order: "original", prior: 500)
        let match = suggestions(-300, [change], entries: entries, links: links)
        #expect(match.map(\.kind) == [.amountMismatch])
        #expect(match.first?.entryIDs == ["one"] && match.first?.evidenceIDs == ["revision"])
        #expect(suggestions(-800, [change], entries: entries, links: links).isEmpty)
        #expect(suggestions(-500, [event("other-source", 500, source: .bank)], entries: entries, links: links).isEmpty)
    }
}
