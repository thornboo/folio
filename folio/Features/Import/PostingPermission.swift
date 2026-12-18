import SwiftUI

struct PostingOptions {
    var automatic = false
    var allowed = Set<String>()
    var single = "30"
    var total = "100"

    var limits: ReceiptLimits? {
        guard automatic, let cap = Yuan.parse(single), let budget = Yuan.parse(total) else { return nil }
        return ReceiptLimits(accounts: allowed, singleFen: cap, totalFen: budget)
    }
}

struct PostingPermission: View {
    @Binding var options: PostingOptions
    let accounts: [ImportAccount]

    var body: some View {
        Section {
            Toggle("本批自动入账", isOn: $options.automatic)
                .accessibilityIdentifier("receipts.automatic")
            if options.automatic {
                ForEach(accounts) { account in
                    Button {
                        if !options.allowed.insert(account.id).inserted { options.allowed.remove(account.id) }
                    } label: {
                        HStack {
                            Text(account.name).foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: options.allowed.contains(account.id) ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(
                                    options.allowed.contains(account.id) ? FolioTheme.accent : Color.secondary)
                        }.contentShape(Rectangle())
                    }
                    .accessibilityValue(options.allowed.contains(account.id) ? "已选" : "未选")
                    .accessibilityIdentifier("receipts.allow.\(account.name)")
                }
                cap("单笔上限", value: $options.single, id: "single")
                cap("本批总额上限", value: $options.total, id: "total")
            }
        } header: {
            Text("入账授权")
        } footer: {
            if !options.automatic {
                Text("先核对交易明细，确认导入后才会写入账本。")
            } else if options.allowed.isEmpty {
                Text("请勾选允许入账的账户。不会替你指定付款账户。")
            } else if options.limits?.valid != true {
                Text("请填写正数，本批总额不能低于单笔上限。")
            } else {
                Text("只记入本机能核实的成功支出。退款、账户不明、可能重复或超出额度的流水进入待确认。仅此一批有效。")
            }
        }
        .listRowBackground(FolioTheme.card)
    }

    private func cap(_ label: String, value: Binding<String>, id: String) -> some View {
        HStack(spacing: 8) {
            Text(label).fixedSize(horizontal: true, vertical: false)
            TextField("元", text: value).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                .accessibilityLabel(label).accessibilityIdentifier("receipts.\(id)")
            Text("元").foregroundStyle(.secondary).fixedSize()
        }
    }
}
