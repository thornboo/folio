import Foundation
import GRDB
import Testing

@testable import folio

struct MerchantTests {
    @Test func onlyConfirmedSourceAndExactAliasChangeTheDisplay() async throws {
        try await AgentTestLedger.withLedger { store, url in
            try await AgentTestLedger.load([AgentTestLedger.lunch], into: store)
            let bank = try #require(try await store.snapshot().accounts.first?.id)
            let original = "支付宝-云朵面馆（南门店）"
            let manual = try await store.record(.init(kind: .expense, amountFen: 1800, accountID: bank, memo: original))
            let before = try await store.snapshot()
            let event = try #require(before.imports.linked.values.first?.first)
            let suggestion = try #require(MerchantBook.Review(before).suggestions.first)
            #expect(suggestion.name == "云朵面馆" && suggestion.aliases.count == 2)
            #expect(before.entries.allSatisfy { $0.canonicalMerchant == nil })
            let request = UUID()
            for _ in 0..<2 {
                try await store.linkMerchants(Set(suggestion.aliases), as: "云朵面馆总店", requestID: request)
            }
            let linked = try await store.snapshot()
            #expect(linked.cashFen == before.cashFen && linked.entries.count == before.entries.count)
            #expect(linked.entries.allSatisfy { $0.canonicalMerchant == "云朵面馆总店" })
            #expect(linked.merchants.name(for: event) == "云朵面馆总店")
            #expect(linked.imports.linked.values.first?.first?.line == event.line)
            let item = try #require(before.entries.first { $0.id == manual })
            let preferred = try await store.queue.read { db in
                var rows = [item]
                rows[0].canonicalMerchant = "单笔修正"
                try MerchantQueries.apply(db, entries: &rows, imports: before.imports)
                return rows[0].canonicalMerchant
            }
            #expect(preferred == "单笔修正")
            let other = try await store.record(.init(kind: .expense, amountFen: 100, accountID: bank, memo: "云朵面馆"))
            let later = try await store.snapshot()
            #expect(later.entries.first { $0.id == other }?.canonicalMerchant == nil)
            let link = try #require(linked.merchants.links[.init(source: nil, original: original)])
            try await store.unlinkMerchant(link)
            let after = try await store.snapshot()
            let restored = try #require(after.entries.first { $0.id == manual })
            #expect(restored.canonicalMerchant == nil && restored.memo == original)
            #expect(after.merchants.name(for: event) == "云朵面馆总店")
            #expect(try BackupValidation.inspect(url) == LedgerStore.migrations.count)
        }
    }

    @Test func wrapperAndBranchHintsRejectGenericOrMaskedMerchants() {
        func hint(_ name: String) -> String? { MerchantAlias(source: .bank, original: name).suggestedName }
        #expect(hint("微信支付*云朵面馆（北门店）") == "云朵面馆")
        #expect(hint("云朵面馆食材") == "云朵面馆食材")
        #expect(hint("便利店（北门店）") == nil)
        #expect(hint("支付宝-王**") == nil)
        #expect(hint("微信支付") == nil)
    }
}
