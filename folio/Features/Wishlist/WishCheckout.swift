import SwiftUI

/// The default for an exact match is to ask which expense the user meant. Never infer identity
/// from a price alone, and never fall back from an invalid selection to posting a new expense.
struct WishCheckout: View {
    let wish: Wish
    let snapshot: LedgerSnapshot
    @State private var amount: String
    @State private var useExisting: Bool
    @State private var selected = ""
    @State private var accountID: String
    @State private var channel: String
    @State private var category = "购物"
    @State private var request = UUID()

    init(wish: Wish, snapshot: LedgerSnapshot) {
        self.wish = wish
        self.snapshot = snapshot
        let target = wish.draft.targetFen
        _amount = State(initialValue: Yuan.input(target))
        _useExisting = State(initialValue: snapshot.entries.contains { $0.canCompleteWish(priceFen: target) })
        let first = snapshot.accounts.first?.id ?? snapshot.creditAccounts.first?.id ?? ""
        _accountID = State(initialValue: first)
        _channel = State(initialValue: snapshot.creditAccounts.first { $0.id == first }?.kind == .payLater ? "支付宝" : "")
    }

    private var price: Int64 { Yuan.parse(amount) ?? 0 }
    private var matches: [LedgerEntry] { snapshot.entries.filter { $0.canCompleteWish(priceFen: price) } }
    private var payer: LedgerAccount? { snapshot.accounts.first { $0.id == accountID } }
    private var card: CreditAccount? { snapshot.creditAccounts.first { $0.id == accountID } }

    private var canSave: Bool {
        guard price > 0, !wish.cooling(at: Date()) else { return false }
        if useExisting { return matches.contains { $0.id == selected } }
        if let payer { return payer.availableToPayFen >= price }
        guard let card else { return false }
        return card.availableFen.map { $0 >= price } ?? true
    }

    var body: some View {
        LedgerForm(title: "试算与登记购买", canSave: canSave, saveTitle: useExisting ? "关联" : "记账") {
            Section {
                AmountInput(text: $amount, id: "purchase.price")
                    .onChange(of: amount) {
                        selected = ""
                        if !matches.isEmpty { useExisting = true }
                    }
                Picker("登记方式", selection: $useExisting) {
                    Text("新记一笔").tag(false)
                    Text("关联已有").tag(true)
                }.pickerStyle(.segmented)
            } header: {
                Text("\(wish.draft.name) · 实付金额")
            } footer: {
                if !useExisting && !matches.isEmpty {
                    Text("已有 \(matches.count) 笔同金额支出，请核对是否需要关联，避免重复记账。")
                        .foregroundStyle(Color.planWarning)
                } else {
                    Text(useExisting ? "选择已有支出，不会重复记账。" : "按今天购买试算。只在已经付款后点「记账」，不会下单或转账。")
                }
            }
            if useExisting {
                existing
            } else {
                payment
                if price > 0 {
                    if let trial = try? snapshot.plan.simulate(
                        amountFen: price, credit: card, applyingWishFen: wish.reservedFen, cashAccountID: payer?.id,
                        countsAsLiving: category == "餐饮" || category == "交通")
                    {
                        PurchaseImpact(plan: snapshot.plan, trial: trial, wishSavings: wish.reservedFen)
                    } else {
                        Text("暂时无法试算，请核对账户余额、还款日期和资金计划。").foregroundStyle(Color.planWarning)
                    }
                }
            }
        } save: { store in
            guard canSave else { throw WishError.invalidPurchase }
            if useExisting {
                try await store.linkWish(wish, to: selected, amountFen: price, requestID: request)
            } else {
                try await store.recordWishPurchase(
                    wish, from: accountID, amountFen: price, channel: channel,
                    category: category, requestID: request)
            }
        }
    }

    private var payment: some View {
        Section {
            Picker("付款账户", selection: $accountID) {
                ForEach(snapshot.accounts) { Text($0.name).tag($0.id) }
                ForEach(snapshot.creditAccounts) { Text($0.name).tag($0.id) }
            }.accessibilityIdentifier("purchase.account")
                .onChange(of: accountID) { old, _ in
                    if card?.kind == .payLater && channel.isEmpty {
                        channel = "支付宝"
                    } else if snapshot.creditAccounts.first(where: { $0.id == old })?.kind == .payLater
                        && channel == "支付宝"
                    {
                        channel = ""
                    }
                }
            Picker("渠道", selection: $channel) {
                Text("未指定").tag("")
                ForEach(["支付宝", "微信支付", "云闪付", "银行", "现金", "其他"], id: \.self) { Text($0).tag($0) }
            }.accessibilityIdentifier("purchase.channel")
            Picker("分类", selection: $category) {
                ForEach(EntryKind.expense.categories, id: \.self) { Text($0).tag($0) }
            }.accessibilityIdentifier("purchase.category")
        } footer: {
            if let payer {
                Text("\(payer.name) 可用 \(Yuan.format(payer.availableToPayFen))。")
                    .foregroundStyle(payer.availableToPayFen < price ? Color.planWarning : Color.secondary)
            } else if let card, price > 0 {
                let held = min(wish.reservedFen, price)
                Text(
                    "\(card.name) 新增欠款 \(Yuan.format(price))。"
                        + (held > 0 ? "已攒的 \(Yuan.format(held)) 将转为还款预留。" : ""))
            }
        }
    }

    private var existing: some View {
        Section {
            if matches.isEmpty {
                Text("没有匹配的支出。请核对实际成交价，或先导入账单。")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            ForEach(matches) { entry in
                Button {
                    selected = entry.id
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: selected == entry.id ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(selected == entry.id ? Color.blue : Color.secondary)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(entry.title).fontWeight(.medium)
                            Text("\(entry.localTimeLabel) · \(entry.subtitle)")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(Yuan.format(entry.amountFen)).monospacedDigit().minimumScaleFactor(0.6).lineLimit(1)
                    }.padding(.vertical, 4).contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .accessibilityIdentifier("purchase.match")
                    .accessibilityAddTraits(selected == entry.id ? .isSelected : [])
            }
        } header: {
            Text("选择一笔同金额支出")
        } footer: {
            Text("只列出未关联、未撤销且没有退款的有效支出。关联后释放原有心愿预留，信用消费按尚欠本金转作还款预留。")
        }
    }
}
