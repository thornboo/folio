import SwiftUI

/// A file can describe only part of a period. Only the user can confirm that
/// it covers the full account history, or that there was no activity.
struct ReconciliationSettings: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(LedgerSession.self) private var ledger
    let completion: ReconciliationDue?
    @State private var cadence: ReconciliationCadence
    @State private var selected: Set<StatementSource>
    @State private var failed = false

    init(schedule: ReconciliationSchedule, completion: ReconciliationDue? = nil, checked: Set<StatementSource> = []) {
        self.completion = completion
        _cadence = State(initialValue: schedule.cadence)
        _selected = State(initialValue: completion == nil ? schedule.sources : checked)
    }

    var body: some View {
        NavigationStack {
            Form {
                if let completion {
                    Section {
                        Text(completion.period.label).font(.headline)
                        Text("请确认所选来源已覆盖整个对账期，或本期没有流水。标记进度不会修改账本，待确认流水仍会保留。")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                } else {
                    Section {
                        Picker("提醒频率", selection: $cadence) {
                            ForEach(ReconciliationCadence.allCases, id: \.self) { Text($0.title).tag($0) }
                        }.pickerStyle(.segmented)
                    } header: {
                        Text("提醒频率")
                    } footer: {
                        Text("每周一核对上周，每月 1 日核对上月。打开 folio 时在首页提醒，漏掉的周期从最早一期开始。更换频率后从最近完整的一期重新开始。")
                    }
                }
                if completion != nil || cadence != .off {
                    Section(completion == nil ? "需要对账的来源" : "已核对的来源") {
                        ForEach(StatementSource.allCases, id: \.self) { source in
                            if completion?.sources.contains(source) != false {
                                Toggle(
                                    source.name,
                                    isOn: Binding(
                                        get: { selected.contains(source) },
                                        set: { enabled in
                                            if enabled { selected.insert(source) } else { selected.remove(source) }
                                        })
                                )
                                .accessibilityIdentifier("reconciliation.toggle.\(source.rawValue)")
                            }
                        }
                    }
                }
            }
            .navigationTitle(completion == nil ? "定期对账" : "确认对账进度")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(completion == nil ? "保存" : "标记完成") { save() }
                        .disabled(selected.isEmpty && (completion != nil || cadence != .off))
                        .accessibilityIdentifier("reconciliation.scheduleSave")
                }
            }
            .alert("未能保存对账设置", isPresented: $failed) {
                Button("好") {}
            } message: {
                Text("请检查最新的账本和当前对账期，然后重试。")
            }
        }
    }

    private func save() {
        do {
            let today = BusinessDay.local(.now)
            try ledger.updateReconciliation { value, inbox in
                if let completion {
                    try value.complete(completion, sources: selected, inbox: inbox, today: today)
                } else {
                    value.configure(cadence, sources: selected, today: today)
                }
            }
            dismiss()
        } catch { failed = true }
    }
}

struct ReconciliationAccounts: View {
    let plan: ReconciliationPlan
    let accounts: [ImportAccount]
    @Binding var choices: ReconciliationChoices
    @State private var expanded = false

    var body: some View {
        Section {
            DisclosureGroup("核对收付款账户", isExpanded: $expanded) {
                ForEach(plan.documents.indices, id: \.self) { index in
                    let document = plan.documents[index]
                    let defaults = plan.groups.first { $0.document.source == document.source }?.accounts
                    Text("第 \(index + 1) 份 · \(document.source.name)").font(.subheadline.weight(.semibold))
                    ForEach(document.methods, id: \.self) { method in
                        Picker(
                            method,
                            selection: Binding(
                                get: { choices.accounts[index]?[method] ?? defaults?[method] ?? "" },
                                set: { choices.accounts[index, default: [:]][method] = $0 }
                            )
                        ) {
                            Text("待确认").tag("")
                            ForEach(accounts) { account in Text(account.name).tag(account.id) }
                        }
                        .font(.subheadline)
                    }
                }
            }
            if choices.includeHistory
                || plan.groups.contains(where: { group in
                    group.items.contains { $0.decision == .review(.beforeOpening) }
                })
            {
                Toggle("补录开账日前的历史收支", isOn: $choices.includeHistory)
                    .accessibilityIdentifier("reconciliation.history")
                Text("历史收支不改变当前余额。信用账户的历史账单仍需核对。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        } footer: {
            Text("同一份文件内相同付款方式使用同一实际账户。无法区分时请选择「待确认」。")
        }
    }
}
