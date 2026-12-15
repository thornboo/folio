import SwiftUI

extension SmallSpending.Group {
    fileprivate var title: String { id.isEmpty ? "未注明商户" : id }
    fileprivate var symbol: String {
        return entries.first?.symbol ?? "receipt"
    }
}

struct SmallSpendingOverview: View {
    let summary: SmallSpending
    let hidden: Bool
    let show: (String?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                show(nil)
            } label: {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 10) {
                        Text("小额消费").font(.title3.bold())
                        Text("近 30 天").font(.subheadline).foregroundStyle(.secondary)
                        Spacer()
                        Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(hidden ? "••••" : Yuan.format(summary.totalFen))
                            .font(.system(.largeTitle, design: .rounded, weight: .bold))
                            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.55).privacySensitive()
                        Text("\(summary.entries.count) 笔").foregroundStyle(.secondary)
                    }
                    if !hidden, let first = summary.groups.first {
                        GeometryReader { proxy in
                            let share = CGFloat(first.totalFen) / CGFloat(summary.totalFen)
                            Capsule().fill(.secondary.opacity(0.28))
                                .overlay(alignment: .leading) {
                                    Capsule().fill(
                                        LinearGradient(
                                            colors: [
                                                Color(red: 0.22, green: 0.59, blue: 1),
                                                Color(red: 0.02, green: 0.3, blue: 1),
                                            ],
                                            startPoint: .top, endPoint: .bottom
                                        )
                                    ).frame(width: proxy.size.width * share)
                                }
                        }.frame(height: 10).accessibilityHidden(true)
                    }
                }.padding(.vertical, 5).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityIdentifier("home.small")
            if !hidden, let first = summary.groups.first {
                Divider().padding(.top, 10)
                Button {
                    show(first.id)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: first.symbol).font(.title3).foregroundStyle(.blue).frame(width: 30)
                        Text(first.title).fontWeight(.medium).lineLimit(1)
                        Spacer(minLength: 6)
                        Text("\(first.entries.count) 笔 · \(Yuan.format(first.totalFen))")
                            .font(.subheadline).monospacedDigit().lineLimit(1).minimumScaleFactor(0.65)
                            .foregroundStyle(.secondary).layoutPriority(1).privacySensitive()
                        Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 14).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityIdentifier("home.topSmall")
                Divider()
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
        List {
            Picker("统计范围", selection: $todayOnly) {
                Text("今天").tag(true)
                Text("近 30 天").tag(false)
            }.pickerStyle(.segmented).listRowBackground(Color.clear)
                .listRowInsets(.init(top: 0, leading: 0, bottom: 0, trailing: 0))
                .onChange(of: todayOnly) { merchant = nil }
            if let summary = try? SmallSpending(
                entries: snapshot.entries, today: snapshot.plan.window.today, limitFen: Int64(limit),
                todayOnly: todayOnly
            ) {
                let group = summary.groups.first { $0.id == merchant }
                let entries = group?.entries ?? summary.entries
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("\(group?.title ?? "小额支出") · \(entries.count) 笔").foregroundStyle(.secondary)
                        Text(hidden ? "••••" : Yuan.format(group?.totalFen ?? summary.totalFen))
                            .font(.system(.largeTitle, design: .rounded, weight: .bold))
                            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.55)
                            .accessibilityIdentifier("small.total").privacySensitive()
                        if !hidden, let group {
                            let share = Double(group.totalFen) / Double(summary.totalFen)
                            Text("占这段时间小额支出的 \(share.formatted(.percent.precision(.fractionLength(0))))")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                    }.padding(.vertical, 6)
                    if !summary.groups.isEmpty && !hidden {
                        Picker("商户或备注", selection: $merchant) {
                            Text("全部").tag(nil as String?)
                            ForEach(summary.groups) { item in
                                Text("\(item.title) · \(item.entries.count) 笔 · \(Yuan.format(item.totalFen))").tag(
                                    Optional(item.id))
                            }
                        }.pickerStyle(.navigationLink).accessibilityIdentifier("small.merchant")
                    }
                    limitButton
                } footer: {
                    Text("按原消费金额判断是否计入，合计已扣除退款。转账、还款和待确认流水不计入。")
                }
                if entries.isEmpty {
                    ContentUnavailableView("暂无小额消费", systemImage: "receipt", description: Text("可以调整单笔上限或切换统计范围。"))
                        .listRowBackground(Color.clear)
                } else {
                    Section("消费明细") {
                        ForEach(entries) { entry in
                            VStack(alignment: .trailing, spacing: 0) {
                                EntryRow(entry: entry, hidden: hidden, showTime: true) { select(entry) }
                                if entry.refundedFen > 0 && !hidden {
                                    Text("扣除退款后 \(Yuan.format(entry.amountFen - entry.refundedFen))")
                                        .font(.footnote).foregroundStyle(.secondary).padding(.bottom, 12)
                                }
                            }.listRowInsets(.init(top: 0, leading: 16, bottom: 0, trailing: 16))
                        }
                    }
                }
            } else {
                Section {
                    Text("金额超出可计算范围，请调整单笔上限。")
                    limitButton
                }
            }
        }
        .navigationTitle("小额消费")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { CreditVisibilityButton(hidden: $hidden) }
        .sheet(isPresented: $editing) { SmallLimitEditor(limit: $limit) }
        .onChange(of: limit) { merchant = nil }
        .onChange(of: snapshot.entries.map(\.isReversed)) { merchant = nil }
    }

    private var limitButton: some View {
        Button {
            editing = true
        } label: {
            HStack {
                Text("单笔上限").foregroundStyle(.primary)
                Spacer()
                Text(hidden ? "••••" : Yuan.format(Int64(limit))).monospacedDigit().foregroundStyle(.blue)
                Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier("small.limit").disabled(hidden)
    }
}

private struct SmallLimitEditor: View {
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
                    Text("单笔金额小于或等于上限时，计入小额消费。调整上限只改变统计范围。")
                }
                Button("恢复默认值") { text = Yuan.input(Int64(SmallSpending.defaultLimit)) }
            }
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
                    }.disabled((Yuan.parse(text) ?? 0) <= 0).accessibilityIdentifier("small.save")
                }
            }
        }.presentationDetents([.medium, .large])
    }
}
