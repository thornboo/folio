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
        return card.purchaseCapacityFen.map { $0 >= price } ?? true
    }

    var body: some View {
        LedgerForm(title: "登记购买", canSave: canSave, saveTitle: useExisting ? "关联" : "记账") {
            Section {
                AmountInput(text: $amount, id: "purchase.price")
                    .onChange(of: amount) {
                        selected = ""
                        if !matches.isEmpty { useExisting = true }
                    }
                Picker("登记方式", selection: $useExisting) {
                    Text("新记一笔").tag(false)
                    Text("关联已有支出").tag(true)
                }.pickerStyle(.segmented)
            } header: {
                Text("\(wish.draft.name) · 实付金额")
            } footer: {
                if !useExisting && !matches.isEmpty {
                    Text("已有 \(matches.count) 笔同金额支出，请核对是否需要关联，避免重复记账。")
                        .foregroundStyle(FolioTheme.warning)
                } else {
                    Text(useExisting ? "只关联已记录的支出，不会重复记账。" : "付款后再点「记账」，将新增一笔今天的支出。folio 不会下单或转账。")
                }
            }
            if useExisting {
                existing
            } else {
                payment
                if price > 0 {
                    if let impact = try? WishImpact(
                        wish: wish, in: snapshot, payment: card == nil ? .account(accountID) : .credit(accountID),
                        priceFen: price,
                        countsAsLiving: category == "餐饮" || category == "交通")
                    {
                        PurchaseImpact(plan: snapshot.plan, trial: impact.trial, impact: impact)
                    } else {
                        Text("暂时无法试算，请核对账户余额、还款日期和资金计划。").foregroundStyle(FolioTheme.warning)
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
        } header: {
            Text("付款信息")
        } footer: {
            if let payer {
                Text("\(payer.name) 可用 \(Yuan.format(payer.availableToPayFen))。")
                    .foregroundStyle(payer.availableToPayFen < price ? FolioTheme.warning : FolioTheme.secondaryText)
            } else if let card, price > 0 {
                let held = min(wish.reservedFen, price)
                Text(
                    "\(card.name) 将新增欠款 \(Yuan.format(price))。"
                        + (held > 0 ? "已存的 \(Yuan.format(held)) 将转为还款预留。" : ""))
            }
        }
    }

    private var existing: some View {
        Section {
            if matches.isEmpty {
                Text("没有匹配的支出。请核对实际成交价，或先导入账单。")
                    .font(FolioFont.detail).foregroundStyle(FolioTheme.secondaryText)
            }
            ForEach(matches) { entry in
                Button {
                    selected = entry.id
                } label: {
                    HStack(spacing: FolioLayout.rowGap) {
                        Image(systemName: selected == entry.id ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(selected == entry.id ? FolioTheme.accent : FolioTheme.secondaryText)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(entry.title).font(FolioFont.headline)
                            Text("\(entry.localTimeLabel) · \(entry.subtitle)")
                                .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
                        }
                        Spacer()
                        FolioLedgerAmount(Yuan.format(entry.amountFen)).font(FolioFont.amount)
                    }
                    .padding(.vertical, 4)
                    .frame(minHeight: FolioLayout.minHit)
                    .contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .accessibilityIdentifier("purchase.match")
                    .accessibilityAddTraits(selected == entry.id ? .isSelected : [])
            }
        } header: {
            Text("选择一笔同金额支出")
        } footer: {
            Text("只列出金额一致、尚未关联且未退款的支出。")
        }
    }
}
