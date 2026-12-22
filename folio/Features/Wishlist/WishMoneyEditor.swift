import SwiftUI

struct WishMoneyEditor: View {
    let wish: Wish
    let snapshot: LedgerSnapshot
    let releasing: Bool
    private let funding: FundingOffer?
    @State private var amount: String
    @State private var request = UUID()

    init(wish: Wish, snapshot: LedgerSnapshot, releasing: Bool, funding: FundingOffer? = nil) {
        self.wish = wish
        self.snapshot = snapshot
        self.releasing = releasing
        self.funding = funding
        _amount = State(initialValue: funding.map { Yuan.input($0.maximumFen) } ?? "")
    }

    private var plan: CashPlan { snapshot.plan }
    private var maximum: Int64 {
        releasing ? wish.reservedFen : min(wish.maximumAddition(in: plan), funding?.maximumFen ?? .max)
    }
    private var action: String { releasing ? "释放" : "预留" }
    private var valid: Bool {
        guard let value = Yuan.parse(amount) else { return false }
        return value > 0 && value <= maximum
    }

    var body: some View {
        LedgerForm(title: releasing ? "释放预留" : "为心愿攒钱", canSave: valid, saveTitle: action) {
            Section {
                AmountInput(text: $amount, id: "wish.money")
                HStack {
                    Text("最多可\(action) \(Yuan.format(maximum))")
                        .font(FolioFont.detail).monospacedDigit().foregroundStyle(FolioTheme.secondaryText)
                    Spacer()
                    Button("全部") { amount = Yuan.input(maximum) }
                        .frame(minWidth: FolioLayout.minHit, minHeight: FolioLayout.minHit)
                        .accessibilityIdentifier("wish.maximum").disabled(maximum == 0)
                }
            } header: {
                Text(wish.draft.name)
            } footer: {
                if !releasing && plan.projection == nil {
                    Text(WishError.noProjection.errorDescription ?? "")
                } else if maximum == 0 {
                    Text("暂时没有可以预留的钱，先核对资金计划吧。")
                } else if let value = Yuan.parse(amount), value > maximum {
                    Text("请将金额调到可\(action)范围内。").foregroundStyle(FolioTheme.warning)
                } else {
                    Text("只调整账本里的心愿预留，不改变账户余额。")
                }
            }
            Section("心愿进度") {
                LabeledContent("目标金额", value: Yuan.format(wish.draft.targetFen))
                LabeledContent("已存", value: Yuan.format(wish.reservedFen))
                if valid, let value = Yuan.parse(amount) {
                    let change = releasing ? -value : value
                    LabeledContent("\(action)后已存", value: Yuan.format(wish.reservedFen + change))
                        .fontWeight(.semibold)
                }
            }
            .monospacedDigit()
            Section {
                if let current = plan.projection {
                    LabeledContent("当前可支配", value: Yuan.format(current.discretionaryFen))
                }
                if let cost = plan.livingCostFen {
                    LabeledContent("剩余基本生活费", value: Yuan.format(cost))
                }
                if valid, let value = Yuan.parse(amount) {
                    let change = releasing ? -value : value
                    if let current = plan.projection {
                        LabeledContent("\(action)后可支配", value: Yuan.format(current.discretionaryFen - change))
                            .fontWeight(.semibold).accessibilityIdentifier("wish.moneyAfter")
                    }
                }
            } header: {
                Text("对本期的影响")
            } footer: {
                if !releasing && plan.livingCostFen == nil {
                    Text("还没有设置基本生活费，请为接下来的日常开销留足余量。")
                }
            }
            .monospacedDigit()
            if !releasing && (!plan.gaps.isEmpty || !snapshot.imports.pending.isEmpty) {
                Label("有待确认的账单或扣款账户余额不足，请先核对。", systemImage: "exclamationmark.triangle")
                    .font(FolioFont.detail).foregroundStyle(FolioTheme.warning)
            }
        } save: { store in
            guard let value = Yuan.parse(amount), valid else { throw WishError.invalidAmount }
            try await store.adjustWish(wish, by: releasing ? -value : value, requestID: request, funding: funding)
        }
    }
}

struct WishAllocationEditor: View {
    let snapshot: LedgerSnapshot
    let original: WishAllocation
    @State private var amount: String
    @State private var request = UUID()

    init(snapshot: LedgerSnapshot, proposal: WishAllocation) {
        self.snapshot = snapshot
        self.original = proposal
        _amount = State(initialValue: Yuan.input(proposal.totalFen))
    }

    private var selection: WishAllocation? {
        guard let value = Yuan.parse(amount), value > 0, value <= original.totalFen,
            let allocation = snapshot.wishAllocation(limitFen: value), allocation.releasing == original.releasing
        else { return nil }
        return allocation
    }
    private var release: Bool { original.releasing }

    var body: some View {
        LedgerForm(
            title: release ? "释放建议" : "分配建议", canSave: selection != nil,
            saveTitle: release ? "确认释放" : "确认分配"
        ) {
            Section {
                AmountInput(text: $amount, id: "wish.allocationAmount")
                LabeledContent(release ? "本期缺口" : "还可额外安排", value: Yuan.format(original.budgetFen))
                if let floor = original.livingCostFen {
                    LabeledContent("剩余基本生活费", value: Yuan.format(floor))
                }
            } header: {
                Text(release ? "本次释放" : "本次预留")
            } footer: {
                if selection == nil {
                    Text("请输入大于零且不超过 \(Yuan.format(original.totalFen)) 的金额。").foregroundStyle(FolioTheme.warning)
                } else {
                    Text(
                        release
                            ? "优先释放低优先级、目标日期较晚的心愿，包含已暂停的心愿。"
                            : "已留足基本生活费。优先分给优先级高、目标日期近的心愿，跳过收藏和暂停的项目。")
                }
            }
            if let proposal = selection {
                Section("调整明细") {
                    ForEach(proposal.lines) { line in
                        VStack(alignment: .leading, spacing: 6) {
                            LabeledContent(line.name, value: (release ? "" : "+") + Yuan.format(line.changeFen))
                                .font(FolioFont.headline).monospacedDigit()
                            Text("已存 \(Yuan.format(line.beforeFen)) → \(Yuan.format(line.afterFen))")
                                .font(FolioFont.detail).monospacedDigit().foregroundStyle(FolioTheme.secondaryText)
                        }.padding(.vertical, 3)
                    }
                }
                Section {
                    LabeledContent("调整后可支配", value: Yuan.format(proposal.afterFen)).fontWeight(.semibold)
                    if proposal.remainingFen > 0 {
                        LabeledContent(release ? "仍有缺口" : "仍可安排", value: Yuan.format(proposal.remainingFen))
                            .foregroundStyle(release ? FolioTheme.warning : FolioTheme.secondaryText)
                    }
                } footer: {
                    Text("确认后一次调整以上心愿的预留，不会转账或改变任何账户的余额。")
                }
            }
        } save: { store in
            guard let selection else { throw WishError.allocationChanged }
            try await store.applyWishAllocation(selection, requestID: request)
        }
    }
}
