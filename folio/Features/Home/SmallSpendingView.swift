import SwiftUI

extension SmallSpending.Group {
    fileprivate var title: String { id.isEmpty ? "未注明商户" : id }
    fileprivate var style: FolioCategoryStyle {
        if isCategory { return FolioCategoryStyle.forCategory(id) }
        if let first = entries.first { return first.categoryStyle }
        return FolioCategoryStyle.forCategory(nil, kind: .expense, title: title)
    }
}

struct SmallSpendingView: View {
    let snapshot: LedgerSnapshot
    @Binding var hidden: Bool
    @Binding var limit: Int
    let select: (LedgerEntry) -> Void
    @State private var selection: String?
    @State private var byCategory = false
    @State private var days = 30
    @State private var editing = false

    init(
        snapshot: LedgerSnapshot, merchant: String?, hidden: Binding<Bool>, limit: Binding<Int>,
        select: @escaping (LedgerEntry) -> Void
    ) {
        self.snapshot = snapshot
        self.select = select
        _selection = State(initialValue: merchant)
        _hidden = hidden
        _limit = limit
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Picker("统计范围", selection: $days) {
                    Text("今天").tag(1)
                    ForEach([30, 60, 90], id: \.self) { Text("近 \($0) 天").tag($0) }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("small.period")

                if let summary = try? SmallSpending(
                    entries: snapshot.entries, today: snapshot.plan.window.today, limitFen: Int64(limit), days: days
                ) {
                    let groups = byCategory ? summary.categoryGroups : summary.groups
                    let group = groups.first { $0.id == selection }
                    let scope = group ?? summary.all
                    let entries = scope.entries

                    FolioCard(padding: 18) {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Text("\(group?.title ?? "小额支出") · \(entries.count) 笔")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                FolioHelpTip(
                                    title: "小额消费统计规则",
                                    message: "按原扣款金额筛选，只合计扣除退款后自己承担的部分。商户按统一后的名称或备注分组。同一笔消费在每个一级分类下只计一次，金额只算该分类的份额。"
                                )
                            }
                            Text(hidden ? "••••" : Yuan.format(scope.totalFen))
                                .font(.system(size: 36, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .contentTransition(.numericText())
                                .lineLimit(1)
                                .minimumScaleFactor(0.55)
                                .accessibilityIdentifier("small.total")
                                .privacySensitive()
                            if !hidden, let average = scope.averageTicketFen {
                                FolioAmountPair(
                                    leftTitle: "有消费的天数", leftValue: "\(scope.activeDays) 天", leftID: "small.activeDays",
                                    rightTitle: "平均每笔", rightValue: Yuan.format(average), rightID: "small.average")
                            }
                            if !hidden, let group {
                                let share = group.share(of: summary.totalFen)
                                VStack(alignment: .leading, spacing: 6) {
                                    FolioProgressBar(fraction: share, tint: group.style.color, height: 8)
                                    Text("占这段时间小额支出的 \(share.formatted(.percent.precision(.fractionLength(0...1))))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .accessibilityIdentifier("small.share")
                                }
                            }
                            FolioDivider(inset: 0)
                            limitButton
                        }
                    }

                    if !groups.isEmpty && !hidden {
                        filters(groups, selected: group?.id)
                    }

                    if entries.isEmpty {
                        FolioCard(padding: 28) {
                            VStack(spacing: 10) {
                                FolioIconBadge(symbol: "receipt", color: FolioTheme.accent, size: 48)
                                Text("暂无小额消费").font(.headline)
                                Text("可以调高单笔上限，或切换统计范围。").font(.subheadline).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 10) {
                            FolioSectionHeader("消费明细", subtitle: "\(entries.count) 笔")
                            FolioCard(padding: 6) {
                                LazyVStack(spacing: 0) {
                                    ForEach(entries) { entry in
                                        ticket(entry, in: scope)
                                            .padding(.horizontal, 10)
                                        if entry.id != entries.last?.id {
                                            FolioDivider(inset: 62)
                                        }
                                    }
                                }
                            }
                        }
                    }
                } else {
                    FolioCard {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("金额超出可计算范围，请调整单笔上限。").font(.subheadline)
                            limitButton
                        }
                    }
                }
            }
            .frame(maxWidth: 640)
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 32)
            .frame(maxWidth: .infinity)
        }
        .folioCanvasBackground()
        .navigationTitle("小额消费")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { CreditVisibilityButton(hidden: $hidden) }
        .sheet(isPresented: $editing) {
            AmountVisibilityGate { SmallLimitEditorSheet(limit: $limit) }
        }
        .onChange(of: limit) { selection = nil }
        .onChange(of: snapshot.entries.map(\.isReversed)) { selection = nil }
    }

    @ViewBuilder private func ticket(_ entry: LedgerEntry, in scope: SmallSpending.Group) -> some View {
        if entry.expenseParts.isEmpty && entry.refundedFen == 0 && entry.canonicalMerchant == nil {
            EntryRow(entry: entry, hidden: hidden, showTime: true) { select(entry) }
        } else {
            let categories = scope.isCategory ? [scope.id] : entry.categoryTotals(primary: true).keys.sorted()
            let style = FolioCategoryStyle.forCategory(categories.first)
            Button {
                select(entry)
            } label: {
                FolioLedgerLine(symbol: style.symbol, tint: entry.amountColor) {
                    Text(entry.merchantName ?? entry.kind.title).font(FolioFont.headline)
                    Text("\(categories.joined(separator: "、")) · \(entry.subtitle)")
                        .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText).lineLimit(2)
                    Text(entry.localTimeLabel).font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
                } value: {
                    FolioLedgerAmount(hidden ? "••••" : "−" + Yuan.format(scope.amountFen(for: entry)))
                        .font(FolioFont.amount).privacySensitive()
                    Text(scope.isCategory ? "本分类份额" : "个人净支出")
                        .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("entry.active")
            .contextMenu {
                Button("查看详情", systemImage: "doc.text.magnifyingglass") { select(entry) }
            }
        }
    }

    private func filters(_ groups: [SmallSpending.Group], selected: String?) -> some View {
        VStack(spacing: 8) {
            Picker("分组方式", selection: $byCategory) {
                Text("按商户").tag(false)
                Text("按分类").tag(true)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("small.grouping")
            .onChange(of: byCategory) { selection = nil }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 8) {
                    FolioChip(title: "全部", selected: selected == nil) { selection = nil }
                    ForEach(groups) { item in
                        FolioChip(
                            title: "\(item.title) · \(item.entries.count) 笔 · \(Yuan.format(item.totalFen))",
                            tint: item.style.color, selected: selected == item.id
                        ) {
                            selection = item.id
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            .id(byCategory)
            .accessibilityIdentifier(byCategory ? "small.category" : "small.merchant")
        }
        .privacySensitive()
    }

    private var limitButton: some View {
        Button {
            editing = true
        } label: {
            HStack {
                Text("单笔统计上限")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                Spacer()
                Text(hidden ? "••••" : Yuan.format(Int64(limit)))
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(FolioTheme.accent)
                Image(systemName: "chevron.right")
                    .font(.caption2.bold())
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("small.limit")
    }
}

struct SmallLimitEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var limit: Int
    @State private var text: String

    init(limit: Binding<Int>) {
        _limit = limit
        _text = State(initialValue: Yuan.input(Int64(limit.wrappedValue)))
    }

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    Section {
                        AmountInput(text: $text, id: "small.amount")
                    } footer: {
                        Text("单笔消费不超过此上限时计入小额消费统计。")
                    }
                    Button("恢复默认值（¥\(Yuan.input(Int64(SmallSpending.defaultLimit)))）") {
                        text = Yuan.input(Int64(SmallSpending.defaultLimit))
                    }
                }
                .listRowBackground(FolioTheme.card)
            }
            .scrollContentBackground(.hidden)
            .background(FolioTheme.canvas.ignoresSafeArea())
            .navigationTitle("小额消费上限").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        guard let amount = Yuan.parse(text), amount > 0, let exact = Int(exactly: amount) else {
                            return
                        }
                        limit = exact
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled((Yuan.parse(text) ?? 0) <= 0)
                    .accessibilityIdentifier("small.save")
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
