import SwiftUI

/// Only the proposed entries affect these totals. A second source can add
/// evidence to either the current ledger or a purchase in this selection.
struct ReconciliationResults: View {
    let plan: ReconciliationPlan
    let accounts: [ImportAccount]
    @Binding var held: Set<Int>

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    metric("补录", plan.newCount, .primary)
                    metric("关联", plan.matches, FolioTheme.accent)
                    metric("待确认", plan.pending, plan.pending > 0 ? .orange : .secondary)
                }
                Divider()
                HStack {
                    amount("补录支出", \.expenseFen)
                    amount("补录收入", \.incomeFen)
                }
                let skipped = plan.documents.reduce(0) { $0 + $1.skipped.count }
                let repeated = plan.repeatedInSelection
                Text("账本已有 \(plan.duplicates - repeated) · 本批重复 \(repeated) · 跳过 \(skipped) · 范围外 \(plan.outside)")
                    .font(.footnote).foregroundStyle(.secondary)
                let historical = plan.groups.reduce(0) { $0 + $1.historyCount }
                if historical > 0 {
                    Text("含 \(historical) 笔开账日前的收支，只补历史，余额不变。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 6).monospacedDigit()
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("reconciliation.summary")
        } footer: {
            Text("仅补录计入收支。重复导出会逐笔查重，较早日期的新流水也能补录。展开来源可查看关联依据。")
        }
        .listRowBackground(FolioTheme.card)

        Section("按来源核对") {
            ForEach(StatementSource.allCases, id: \.self) { source in
                let files = plan.documents.indices.filter { plan.documents[$0].source == source }
                if !files.isEmpty {
                    SourceRows(
                        source: source, files: files, plan: plan, accounts: accounts, held: $held)
                }
            }
        }
        .listRowBackground(FolioTheme.card)
    }

    private func metric(_ label: String, _ number: Int, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(number)").font(.system(.title, design: .rounded).bold()).foregroundStyle(color)
            Text(label).font(.subheadline).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func amount(_ label: String, _ field: KeyPath<ImportPreview, Int64>) -> some View {
        let total = try? plan.groups.reduce(Int64(0)) { try sumFen($0, $1[keyPath: field]) }
        return VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(total.map(Yuan.format) ?? "金额超限").font(.headline).lineLimit(1).minimumScaleFactor(0.55)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct SourceRows: View {
    let source: StatementSource
    let files: [Int]
    let plan: ReconciliationPlan
    let accounts: [ImportAccount]
    @Binding var held: Set<Int>
    @State private var expanded = false
    @State private var limit = 30
    @State private var skippedLimit = 30
    @State private var filter = Filter.all

    private enum Filter: String, CaseIterable {
        case all = "全部"
        case pending = "待确认"
        case linked = "关联"
        case missing = "补录"
        case repeated = "重复"

        func includes(_ item: ImportProposal) -> Bool {
            switch self {
            case .all: true
            case .pending: item.needsReview
            case .linked: item.isMatch
            case .missing: item.decision == .post
            case .repeated: item.decision == .duplicate
            }
        }
    }

    var body: some View {
        let group = plan.groups.first { $0.document.source == source }
        let items = group?.items ?? []
        let skipped = files.reduce(0) { $0 + plan.documents[$1].skipped.count }
        DisclosureGroup(isExpanded: $expanded) {
            if expanded {
                if skipped > 0 {
                    DisclosureGroup("跳过 \(skipped) 行") {
                        ForEach(files, id: \.self) { file in
                            let missed = plan.documents[file].skipped
                            ForEach(missed.prefix(skippedLimit)) { row in
                                LabeledContent("第 \(file + 1) 份 · 第 \(row.row) 行", value: row.reason)
                                    .font(.caption)
                            }
                            if missed.count > skippedLimit {
                                Button("第 \(file + 1) 份还有 \(missed.count - skippedLimit) 行") { skippedLimit += 30 }
                            }
                        }
                    }
                }
                if !items.isEmpty {
                    Picker("交易明细", selection: $filter) {
                        ForEach(Filter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.onChange(of: filter) { limit = 30 }
                    let visible = items.filter(filter.includes)
                    if visible.isEmpty {
                        Text("此筛选下没有流水").font(.footnote).foregroundStyle(.secondary)
                    }
                    ForEach(visible.prefix(limit)) { item in
                        details(item, rule: group?.ruleNotices[item.id])
                    }
                    if visible.count > limit {
                        Button("继续查看 · 剩余 \(visible.count - limit) 笔") { limit += 30 }
                    }
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(source.name).font(.headline)
                    Text("\(files.count) 份").font(.caption).foregroundStyle(.secondary)
                }
                if let range = range(of: items) {
                    Text("流水日期 · \(range)").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("范围内没有可读取的流水").font(.caption).foregroundStyle(.secondary)
                }
                let summary =
                    "补录 \(group?.newCount ?? 0) · 关联 \(group?.matchedCount ?? 0) · 待确认 \(group?.reviewCount ?? 0)"
                Text("\(summary) · 重复 \(group?.duplicates ?? 0) · 跳过 \(skipped)")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .monospacedDigit().padding(.vertical, 4)
            .accessibilityIdentifier("reconciliation.source.\(source.rawValue)")
        }
    }

    private func range(of items: [ImportProposal]) -> String? {
        guard let first = items.min(by: { $0.line.date < $1.line.date }),
            let last = items.max(by: { $0.line.date < $1.line.date })
        else { return nil }
        return ReconciliationPeriod(start: first.line.day, end: last.line.day).label
    }

    private func details(_ item: ImportProposal, rule: ImportRuleNotice?) -> some View {
        let line = item.line
        let account = accounts.first { $0.id == item.accountID }?.name ?? "待确认"
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(line.merchant).font(.subheadline.weight(.medium))
                Spacer(minLength: 4)
                Text(Yuan.format(line.amountFen)).font(.subheadline.bold()).monospacedDigit()
            }.foregroundStyle(.primary)
            if let origin = plan.origins[item.id] {
                Text("第 \(origin.file + 1) 份 · 第 \(origin.row) 行 · \(line.timeLabel)")
            }
            Text("\(line.flowTitle) · \(line.method) → \(account)")
            if case .match(let id) = item.decision, let target = plan.targets[id] {
                let name = target.source?.name ?? "账本"
                let when = target.date.formatted(date: .numeric, time: .standard)
                Text("\(target.projected ? "关联本批" : "关联已有") · \(name) · \(target.merchant) · \(when)")
                    .foregroundStyle(FolioTheme.accent)
                Text("同一账户、商户、方向和金额，交易时间相近。仅关联凭证。")
            } else if item.decision == .duplicate {
                Text("与本批或账本中的流水重复，已跳过。")
            } else {
                Text(item.detail).foregroundStyle(item.tint)
            }
            if let rule {
                Text(rule.exclusion.map { "未套用规则 · " + $0 } ?? "自动分类 · \(rule.category.path)")
            } else if item.decision == .post, let category = item.category {
                Text("分类 · \(category)")
            }
            if item.decision == .post || item.isMatch || held.contains(item.id) {
                Button(held.contains(item.id) ? "重新匹配" : "留待确认") {
                    if !held.insert(item.id).inserted { held.remove(item.id) }
                }.buttonStyle(.borderless).font(.subheadline)
                    .accessibilityIdentifier("reconciliation.hold.\(item.id)")
            }
        }
        .font(.caption).foregroundStyle(.secondary)
        .padding(.vertical, 5).privacySensitive()
    }
}
