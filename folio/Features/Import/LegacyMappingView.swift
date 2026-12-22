import SwiftUI

struct LegacyMappingView: View {
    let labels: [String]
    let categories: [LegacyRow]
    let snapshot: LedgerSnapshot
    let suggested: [String: String]
    @Binding var options: LegacyOptions

    var body: some View {
        let catalog = LegacyCategoryMap(snapshot: snapshot)
        return List {
            Section {
                ForEach(labels, id: \.self) { label in
                    Picker(label.isEmpty ? "原表未填账户" : label, selection: account(label)) {
                        Text("请选择").tag("")
                        ForEach(snapshot.accounts) { Text($0.name).tag($0.id) }
                        ForEach(snapshot.creditAccounts) { Text("\($0.name) · 信用").tag($0.id) }
                    }
                }
            } header: {
                Text("原账户 → 实际收付款账户")
            } footer: {
                Text("同名账户会自动匹配。原表没有账户时，选择适用于这些记录的实际账户。转账的两端必须是不同的现金类账户。换账户后请重新核对重复项。")
            }
            if !categories.isEmpty {
                Section {
                    ForEach(categories) { row in
                        let key = LegacyCategoryKey(row: row)
                        let label = key.path.isEmpty ? "原表未分类" : key.path
                        Picker("\(key.kind.title) · \(label)", selection: category(key)) {
                            Text(key.path.isEmpty ? "按每笔内容建议" : "建议 · \(catalog.suggested(for: row) ?? label)").tag(
                                nil as String?)
                            Text("不分类").tag(Optional(""))
                            ForEach(catalog.choices(for: key), id: \.self) { path in
                                Text(path).tag(Optional(path))
                            }
                        }
                    }
                } header: {
                    Text("收支分类")
                } footer: {
                    Text("优先匹配已有分类，保留二级分类。确认前可查看每笔的最终分类。关联已有流水不会覆盖原分类。")
                }
            }
        }
        .privacySensitive()
        .navigationTitle("账户与分类映射")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func account(_ key: String) -> Binding<String> {
        Binding {
            options.accounts[key] ?? suggested[key] ?? ""
        } set: { value in
            options.accounts[key] = value
            options.choices = options.choices.filter { $0.value == .skip }
        }
    }

    private func category(_ key: LegacyCategoryKey) -> Binding<String?> {
        Binding(get: { options.categories[key] }, set: { options.categories[key] = $0 })
    }
}

struct LegacyRowLabel: View {
    let item: LegacyItem
    let inRange: Bool

    var body: some View {
        let row = item.row
        let title = row.merchant ?? row.memo ?? row.category ?? row.kind.title
        VStack(alignment: .leading, spacing: 4) {
            PlanValueLine(title, amount: Yuan.format(row.amountFen))
            Text("第 \(row.row) 行 · \(row.day) · \(row.kind.title) · \(row.account ?? "未填账户")")
                .font(FolioFont.caption).foregroundStyle(.secondary)
            Text(status).font(FolioFont.caption).foregroundStyle(
                item.needsReview ? FolioTheme.warning : FolioTheme.secondaryText)
        }
        .contentShape(Rectangle())
    }

    private var status: String {
        switch item.decision {
        case .add:
            let action = item.historical ? "仅补历史" : "新增"
            return [action, item.category, item.project].compactMap { $0 }.joined(separator: " · ")
        case .link: return "关联已有流水"
        case .duplicate: return "已识别为重复，不再记账"
        case .review(let reason): return reason
        case .skip: return inRange ? "本次跳过" : "日期范围外，已跳过"
        }
    }
}

struct LegacyRowView: View {
    let item: LegacyItem
    let snapshot: LedgerSnapshot
    @Binding var options: LegacyOptions
    @Environment(\.dismiss) private var dismiss
    @State private var time: Date?
    @State private var separate = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LegacyRowLabel(item: item, inRange: true)
                    if let name = account(item.accountID) {
                        LabeledContent("匹配账户", value: name)
                    }
                    if let name = account(item.destinationID) {
                        LabeledContent("转入账户", value: name)
                    }
                    if let book = item.row.book { LabeledContent("原账本", value: book) }
                    if let category = item.row.category {
                        LabeledContent(
                            "原分类", value: [category, item.row.subcategory].compactMap { $0 }.joined(separator: " / "))
                    }
                    if let channel = item.row.channel { LabeledContent("支付渠道", value: channel) }
                    if let merchant = item.row.merchant { LabeledContent("原商户", value: merchant) }
                    if let memo = item.row.memo { LabeledContent("原备注", value: memo) }
                    if !item.row.tags.isEmpty { LabeledContent("原标签", value: item.row.tags.joined(separator: "、")) }
                    if !item.row.dateOnly { LabeledContent("交易时间", value: item.date.ledgerTime) }
                }
                if item.sourceKey == nil || !isDuplicate {
                    Section {
                        accountPicker(destination: false)
                        if item.row.kind == .transfer { accountPicker(destination: true) }
                    } header: {
                        Text("只调整这一笔")
                    } footer: {
                        Text("适用于原表没写账户，或少数几笔用了其他卡的情况。调整后会重新查重。")
                    }
                    if item.row.dateOnly { timePicker }
                }
                if case .duplicate(let id) = item.decision {
                    Section("重复记录") {
                        if let existing = snapshot.entries.first(where: { $0.id == id }) {
                            candidate(existing)
                        } else {
                            Text("这份导出中已有相同的交易。")
                        }
                    }
                } else {
                    if !item.candidates.isEmpty { candidates }
                    actions
                }
            }
            .privacySensitive()
            .navigationTitle("核对第 \(item.row.row) 行")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("返回") { dismiss() } }
            }
        }
    }

    private var isDuplicate: Bool {
        if case .duplicate = item.decision { return true }
        return false
    }

    private func accountPicker(destination: Bool) -> some View {
        let label = destination ? "转入账户" : (item.row.kind == .income ? "收款账户" : "付款账户")
        let selection = Binding<String> {
            (destination ? options.destinationOverrides[item.id] : options.sourceOverrides[item.id]) ?? ""
        } set: { value in
            if destination {
                options.destinationOverrides[item.id] = cleaned(value)
            } else {
                options.sourceOverrides[item.id] = cleaned(value)
            }
            resolve(nil)
        }
        return Picker(label, selection: selection) {
            Text("沿用统一映射").tag("")
            ForEach(snapshot.accounts) { Text($0.name).tag($0.id) }
            if item.row.kind == .expense {
                ForEach(snapshot.creditAccounts) { Text("\($0.name) · 信用").tag($0.id) }
            }
        }
        .pickerStyle(.menu)
    }

    private func account(_ id: String?) -> String? {
        snapshot.accounts.first { $0.id == id }?.name ?? snapshot.creditAccounts.first { $0.id == id }?.name
    }

    private var timePicker: some View {
        let start = Calendar.current.startOfDay(for: item.row.date)
        let end = Calendar.current.date(byAdding: .day, value: 1, to: start)?.addingTimeInterval(-1) ?? item.row.date
        let selection = Binding(get: { time ?? item.date }, set: { time = $0 })
        return Section {
            DatePicker("实际交易时间", selection: selection, in: start...end, displayedComponents: .hourAndMinute)
            Button("按这个时间重新核对") {
                options.times[item.id] = selection.wrappedValue
                resolve(nil)
            }
            .disabled(BusinessDay.local(selection.wrappedValue) != item.row.day || selection.wrappedValue > Date())
            if options.times[item.id] != nil {
                Button("恢复为仅有日期") {
                    options.times[item.id] = nil
                    resolve(nil)
                }
            }
        } footer: {
            Text("原表没有具体时间。请按原始凭证补充同一天的实际时间，避免在开账当天重复改变余额。")
        }
    }

    private var candidates: some View {
        let ids = Set(item.candidates)
        return Section {
            ForEach(snapshot.entries.filter { ids.contains($0.id) }) { entry in
                Button {
                    resolve(.link(entry.id))
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        candidate(entry)
                        Label("关联这笔流水", systemImage: "link").font(FolioFont.detail)
                    }
                }
                .accessibilityIdentifier("migration.link.\(entry.id)")
            }
        } header: {
            Text("已有流水")
        } footer: {
            Text("只有确认同一笔交易时才关联。保留原流水和余额，不再计入收支。")
        }
    }

    private func candidate(_ entry: LedgerEntry) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            PlanValueLine(entry.title, amount: Yuan.format(entry.amountFen))
            Text("\(entry.localTimeLabel) · \(entry.subtitle)").font(FolioFont.caption).foregroundStyle(.secondary)
        }
    }

    private var actions: some View {
        Section {
            if item.canSeparate {
                Button("确认为另一笔交易") { separate = true }
                    .accessibilityIdentifier("migration.separate")
                    .confirmationDialog("确认是独立交易？", isPresented: $separate, titleVisibility: .visible) {
                        Button("作为另一笔新增") { resolve(.separate) }
                        Button("取消", role: .cancel) {}
                    } message: {
                        Text("确认后将单独计入这笔交易。若已经记过，请返回关联原流水或跳过。")
                    }
            }
            if options.choices[item.id] != nil {
                Button("重新自动核对") { resolve(nil) }
            }
            if item.decision != .skip {
                Button("本次跳过") { resolve(.skip) }.accessibilityIdentifier("migration.skip")
            }
        }
    }

    private func resolve(_ choice: LegacyOptions.Choice?) {
        options.choices[item.id] = choice
        dismiss()
    }
}
