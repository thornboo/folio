import SwiftUI

extension SmallSpending.Group {
    fileprivate var title: String { id.isEmpty ? "未注明商户" : id }
    fileprivate var style: FolioCategoryStyle {
        if let first = entries.first { return first.categoryStyle }
        return FolioCategoryStyle.forCategory(nil, kind: .expense, title: title)
    }
}

struct SmallSpendingOverview: View {
    let summary: SmallSpending
    let hidden: Bool
    let show: (String?) -> Void

    var body: some View {
        FolioCard(padding: 18, cornerRadius: 24) {
            VStack(alignment: .leading, spacing: 14) {
                Button {
                    show(nil)
                } label: {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("小额消费")
                                .font(.headline.weight(.bold))
                                .foregroundStyle(.primary)
                            Text("近 30 天")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(FolioTheme.cardSecondary, in: Capsule())
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.bold())
                                .foregroundStyle(.tertiary)
                        }

                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(hidden ? "••••" : Yuan.format(summary.totalFen))
                                .font(.system(size: 30, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.55)
                                .privacySensitive()
                            Text("共 \(summary.entries.count) 笔")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }

                        if !hidden, let first = summary.groups.first {
                            let share = Double(first.totalFen) / Double(max(1, summary.totalFen))
                            FolioProgressBar(fraction: share, tint: first.style.color, height: 9)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("home.small")

                if !hidden, let first = summary.groups.first {
                    FolioDivider(inset: 0)
                    Button {
                        show(first.id)
                    } label: {
                        HStack(spacing: 10) {
                            FolioIconBadge(symbol: first.style.symbol, color: first.style.color, size: 36)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(first.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text("最常消费 · \(first.entries.count) 笔")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 6)
                            Text(Yuan.format(first.totalFen))
                                .font(.subheadline.weight(.bold))
                                .monospacedDigit()
                                .foregroundStyle(.primary)
                                .privacySensitive()
                            Image(systemName: "chevron.right")
                                .font(.caption2.bold())
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("home.topSmall")
                }
            }
        }
    }
}

struct SmallSpendingView: View {
    let snapshot: LedgerSnapshot
    @Binding var hidden: Bool
    @Binding var limit: Int
    let select: (LedgerEntry) -> Void
    @State private var merchant: String?
    @State private var todayOnly = false
    @State private var editing = false

    init(
        snapshot: LedgerSnapshot, merchant: String?, hidden: Binding<Bool>, limit: Binding<Int>,
        select: @escaping (LedgerEntry) -> Void
    ) {
        self.snapshot = snapshot
        self.select = select
        _merchant = State(initialValue: merchant)
        _hidden = hidden
        _limit = limit
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Picker("统计范围", selection: $todayOnly) {
                    Text("今天").tag(true)
                    Text("近 30 天").tag(false)
                }
                .pickerStyle(.segmented)
                .onChange(of: todayOnly) { merchant = nil }

                if let summary = try? SmallSpending(
                    entries: snapshot.entries, today: snapshot.plan.window.today, limitFen: Int64(limit),
                    todayOnly: todayOnly
                ) {
                    let group = summary.groups.first { $0.id == merchant }
                    let entries = group?.entries ?? summary.entries

                    FolioCard(padding: 18, cornerRadius: 24) {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Text("\(group?.title ?? "小额支出") · \(entries.count) 笔")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                FolioHelpTip(
                                    title: "小额消费统计规则",
                                    message: "按原消费金额是否低于上限判断，合计金额已自动扣除退款。转账、还款和待确认导入流水不计入。"
                                )
                            }
                            Text(hidden ? "••••" : Yuan.format(group?.totalFen ?? summary.totalFen))
                                .font(.system(size: 36, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .lineLimit(1)
                                .minimumScaleFactor(0.55)
                                .accessibilityIdentifier("small.total")
                                .privacySensitive()
                            if !hidden, let group {
                                let share = Double(group.totalFen) / Double(max(1, summary.totalFen))
                                VStack(alignment: .leading, spacing: 6) {
                                    FolioProgressBar(fraction: share, tint: group.style.color, height: 8)
                                    Text("占这段时间小额支出的 \(share.formatted(.percent.precision(.fractionLength(0))))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            FolioDivider(inset: 0)
                            limitButton
                        }
                    }

                    if !summary.groups.isEmpty && !hidden {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                FolioChip(title: "全部", selected: merchant == nil) {
                                    merchant = nil
                                }
                                ForEach(summary.groups) { item in
                                    FolioChip(
                                        title: "\(item.title) · \(item.entries.count)笔",
                                        tint: item.style.color,
                                        selected: merchant == item.id
                                    ) {
                                        merchant = item.id
                                    }
                                }
                            }
                            .padding(.vertical, 2)
                        }
                        .accessibilityIdentifier("small.merchant")
                    }

                    if entries.isEmpty {
                        FolioCard(padding: 28, cornerRadius: 22) {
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
                            FolioCard(padding: 6, cornerRadius: 22) {
                                VStack(spacing: 0) {
                                    ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                                        EntryRow(entry: entry, hidden: hidden, showTime: true) { select(entry) }
                                            .padding(.horizontal, 10)
                                        if index < entries.count - 1 {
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
        .sheet(isPresented: $editing) { SmallLimitEditorSheet(limit: $limit) }
        .onChange(of: limit) { merchant = nil }
        .onChange(of: snapshot.entries.map(\.isReversed)) { merchant = nil }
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
                Section {
                    AmountInput(text: $text, id: "small.amount")
                } footer: {
                    Text("单笔消费不超过此上限时计入小额消费统计。")
                }
                Button("恢复默认值（¥\(Yuan.input(Int64(SmallSpending.defaultLimit)))）") {
                    text = Yuan.input(Int64(SmallSpending.defaultLimit))
                }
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
