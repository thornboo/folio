import SwiftUI

struct BalanceEditor: View {
    let account: BalanceAccount
    @State private var value = ""
    @State private var surplus = false
    @State private var note = ""
    @State private var request = UUID()

    private var observed: Int64? {
        Yuan.parse(value).map { surplus ? -$0 : $0 }
    }

    var body: some View {
        let delta = observed.flatMap { try? account.difference(observedFen: $0) }
        LedgerForm(
            title: "核对余额", canSave: delta != nil && note.unicodeScalars.count <= 160, saveTitle: "保存核对"
        ) {
            Section {
                LabeledContent("账户", value: account.name)
                LabeledContent(account.bookLabel, value: account.display(account.ledgerFen))
                if account.heldFen > 0 {
                    PlanValueLine("其中冻结", amount: Yuan.format(account.heldFen))
                }
                if account.kind.isCredit {
                    Picker("实际金额类型", selection: $surplus) {
                        Text("总欠款").tag(false)
                        Text("溢缴款").tag(true)
                    }
                    .pickerStyle(.segmented)
                }
                AmountInput(text: $value, id: "balance.observed").privacySensitive()
                if let delta {
                    LabeledContent("实际与账面相差", value: account.change(delta))
                        .accessibilityIdentifier("balance.difference")
                } else if observed != nil {
                    Text("差额超出可计算范围，请核对金额。").foregroundStyle(FolioTheme.danger)
                }
            } header: {
                Text(account.kind.isCredit ? "填写平台显示的当前金额" : "填写当前实际总余额")
            } footer: {
                if account.kind.isCredit {
                    Text("总欠款包含已出账和未出账金额。若平台有结余，选「溢缴款」并填入正数。请勿填写可用额度。")
                } else {
                    Text("请用账户总余额核对，包含冻结和预留的钱。不要重复扣除这些金额。")
                }
            }
            Section {
                TextField("核对备注（选填）", text: $note, axis: .vertical)
                    .lineLimit(1...3)
                    .accessibilityIdentifier("balance.note")
                if note.unicodeScalars.count > 160 {
                    Text("备注最多 160 个字符。").foregroundStyle(FolioTheme.danger)
                }
            } footer: {
                Text("保存只留下核对记录。发现差额后，可以先查看原因，再决定是否校准。")
            }
        } save: { store in
            guard let observed else { throw LedgerError.invalidAmount }
            try await store.recordBalanceCheck(
                accountID: account.id, observedFen: observed, expectedLedgerFen: account.ledgerFen, note: note,
                requestID: request)
        }
    }
}

extension BalanceAccount {
    var bookLabel: String { kind.isCredit ? "账面净欠款" : "账面总余额" }

    func display(_ value: Int64) -> String {
        if kind.isCredit && value < 0 && value != .min { return "溢缴款 " + Yuan.format(-value) }
        return Yuan.format(value)
    }

    func change(_ amount: Int64) -> String {
        guard amount != 0 else { return "已相符" }
        let subject = kind.isCredit ? "欠款" : "余额"
        return subject + (amount > 0 ? "多 " : "少 ") + Yuan.format(abs(amount))
    }
}

extension BalanceCheckError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .stale: "账面余额或核对记录有变化，请重新核对。"
        case .alreadyMatched: "余额已相符，无需调整。"
        case .invalidNote: "请将备注控制在 160 个字符内。"
        case .adjustmentUnavailable: "找不到该笔调整，请刷新后重试。"
        }
    }
}
