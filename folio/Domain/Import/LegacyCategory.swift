import Foundation

/// The same label can legitimately exist in both directions.
struct LegacyCategoryKey: Hashable, Sendable, Identifiable {
    let kind: EntryKind
    let path: String
    var id: Self { self }

    init(row: LegacyRow) {
        kind = row.kind
        path = [cleaned(row.category), cleaned(row.subcategory)].compactMap { $0 }.joined(separator: " / ")
    }
}

struct LegacyCategoryMap: Sendable {
    private struct Catalog: Sendable {
        let paths: [String]
        let existing: [String: String]
        let leaves: [String: String]

        init(_ categories: [LedgerCategory], kind: EntryKind) {
            let names = categories.map(\.path)
            let grouped = Dictionary(grouping: names, by: LegacyCategoryMap.normalized)
            existing = grouped.compactMapValues { $0.count == 1 ? $0.first : nil }
            // A leaf name on its own is useful only when its parent is unambiguous.
            let children = names.filter { $0.contains(" / ") }
            leaves = Dictionary(grouping: children) {
                LegacyCategoryMap.normalized($0.components(separatedBy: " / ").last ?? "")
            }.compactMapValues { $0.count == 1 ? $0.first : nil }
            var seen = Set<String>()
            paths = (names + kind.categories).filter { seen.insert($0).inserted }
        }
    }

    private let expense: Catalog
    private let income: Catalog

    init(snapshot: LedgerSnapshot) {
        expense = Catalog(snapshot.expenseCategories, kind: .expense)
        income = Catalog(snapshot.incomeCategories, kind: .income)
    }

    func suggested(for row: LegacyRow) -> String? {
        let key = LegacyCategoryKey(row: row)
        guard let catalog = catalog(for: key.kind) else { return nil }
        if !key.path.isEmpty { return mapped(key, catalog: catalog) }
        let text = [row.merchant, row.memo].compactMap { $0 }.joined(separator: " ")
        guard let hint = StatementValues.suggestedCategory(for: row.kind == .income ? .credit : .payment, text: text)
        else { return nil }
        return catalog.existing[Self.normalized(hint)] ?? hint
    }

    func choices(for key: LegacyCategoryKey) -> [String] {
        guard let catalog = catalog(for: key.kind) else { return [] }
        var choices = catalog.paths
        if !key.path.isEmpty {
            for path in [key.path, mapped(key, catalog: catalog)] where !choices.contains(path) {
                choices.append(path)
            }
        }
        return choices
    }

    private func catalog(for kind: EntryKind) -> Catalog? {
        switch kind {
        case .expense: expense
        case .income: income
        default: nil
        }
    }

    private func mapped(_ key: LegacyCategoryKey, catalog: Catalog) -> String {
        let full = Self.normalized(key.path)
        if let known = catalog.existing[full] { return known }
        var components = key.path.components(separatedBy: " / ")
        let root = Self.normalized(components[0])
        if components.count == 1, !key.kind.categories.contains(key.path), let child = catalog.leaves[root] {
            return child
        }
        // An exact synonym can replace the parent. Keep the user's own
        // subcategory even if folio has to create it during confirmation.
        let names = key.kind == .income ? Self.incomeNames : Self.expenseNames
        components[0] = catalog.existing[root] ?? names[root] ?? components[0]
        let path = components.joined(separator: " / ")
        return catalog.existing[Self.normalized(path)] ?? path
    }

    static func normalized(_ value: String) -> String {
        LedgerProject.normalizedName(value).folding(options: [.widthInsensitive, .caseInsensitive], locale: nil)
    }

    private static let expenseNames = [
        "餐饮美食": "餐饮", "餐费": "餐饮", "餐食": "餐饮", "吃喝": "餐饮", "饮食": "餐饮", "美食": "餐饮", "三餐": "餐饮",
        "交通出行": "交通", "出行": "交通", "公共交通": "交通", "交通费": "交通",
        "购物消费": "购物", "日用百货": "购物", "日用品": "购物", "网购": "购物",
        "住房": "居住", "家居住房": "居住", "房租": "居住", "房屋": "居住",
        "休闲娱乐": "娱乐", "娱乐休闲": "娱乐", "休闲": "娱乐",
        "医疗健康": "医疗", "看病": "医疗", "医疗保健": "医疗",
        "教育": "学习", "学习教育": "学习", "教育培训": "学习",
    ]
    private static let incomeNames = [
        "薪资": "工资", "工资薪金": "工资", "薪水": "工资", "工资收入": "工资",
        "年终奖": "奖金", "绩效奖金": "奖金", "兼职收入": "兼职",
    ]
}
