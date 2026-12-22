import Foundation
import GRDB
import Testing

@testable import folio

struct LegacyCategoryTests {
    @Test func migrationPreservesChildrenAndKeepsIncomeSeparate() async throws {
        try await AgentTestLedger.withLedger { store, _ in
            let day = try #require(CreditCycle.date("2025-02-01"))
            let account = try #require(try await store.snapshot(on: day).accounts.first?.id)
            let payment = try await store.record(.init(kind: .expense, amountFen: 3000, accountID: account), date: day)
            try await store.queue.write { db in
                let labels = try LegacyClassification(db: db)
                let meal = try labels.categoryID(path: "餐饮 / 午餐", kind: .expense)
                let income = try labels.categoryID(path: "餐饮 / 午餐", kind: .income)
                #expect(meal != nil && income != nil && meal != income)
                #expect(try labels.categoryID(path: "餐饮 / 午餐", kind: .expense) == meal)
                let project = try labels.projectID(name: " 出差 A ")
                #expect(try labels.projectID(name: "出差  a") == project)
                try labels.attach(tags: ["出差", "出差", " 午餐 "], to: payment, kind: .expense)
                #expect(try Int.fetchOne(db, sql: "SELECT count(*) FROM posting_tags") == 2)
            }

            let snapshot = try await store.snapshot(on: day)
            let mapping = LegacyCategoryMap(snapshot: snapshot)
            let meal = LegacyRow(
                row: 2, date: day, dateOnly: false, kind: .expense, amountFen: 3000,
                category: "美食", subcategory: "午餐")
            let coffee = LegacyRow(row: 3, date: day, dateOnly: true, kind: .expense, amountFen: 900, merchant: "瑞幸咖啡")
            let salary = LegacyRow(row: 4, date: day, dateOnly: true, kind: .income, amountFen: 100_000, category: "薪资")
            #expect(mapping.suggested(for: meal) == "餐饮 / 午餐")
            #expect(mapping.choices(for: .init(row: meal)).contains("美食 / 午餐"))
            #expect(mapping.suggested(for: coffee) == "餐饮")
            #expect(mapping.suggested(for: salary) == "工资")
            #expect(!mapping.choices(for: .init(row: salary)).contains("购物"))
            for row in [meal, coffee, salary] {
                let suggestion = try #require(mapping.suggested(for: row))
                #expect(mapping.choices(for: .init(row: row)).contains(suggestion))
            }
        }
    }
}
