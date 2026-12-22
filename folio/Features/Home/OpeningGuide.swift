import SwiftUI

/// Every editor commits through the regular ledger path. Moving between steps
/// only changes the view, so an interrupted guide can resume from saved data.
struct OpeningGuide: View {
    private enum Step: Int, CaseIterable {
        case cash, credit, plans, review

        var title: String {
            switch self {
            case .cash: "确认手里的钱"
            case .credit: "补充花呗和信用卡"
            case .plans: "安排接下来的收支"
            case .review: "核对账户与迁移"
            }
        }
    }

    private enum Editor: Identifiable {
        case account(AccountKind)
        case settings, bill, savings

        var id: String {
            switch self {
            case .account(let kind): kind.rawValue
            case .settings: "settings"
            case .bill: "bill"
            case .savings: "savings"
            }
        }
    }

    @Environment(LedgerSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var step = Step.cash
    @State private var editor: Editor?

    var body: some View {
        AmountVisibilityGate {
            if case .ready(let snapshot) = session.state {
                List {
                    Section {
                        Text(step.title).font(FolioFont.section)
                        ProgressView(value: Double(step.rawValue + 1), total: Double(Step.allCases.count))
                            .accessibilityLabel("开账进度")
                    } header: {
                        Text("第 \(step.rawValue + 1) 步，共 \(Step.allCases.count) 步")
                    } footer: {
                        if step == .cash {
                            Text("每次保存都会立即生效。中途退出后，可从「资产 → 设置 → 开账向导」重新核对，已保存的账户无需再填。")
                        }
                    }
                    switch step {
                    case .cash: cash(snapshot)
                    case .credit: credit(snapshot)
                    case .plans: planning(snapshot)
                    case .review: review(snapshot)
                    }
                }
                .id(step)
                .privacySensitive()
                .safeAreaInset(edge: .bottom) { controls(snapshot) }
                .sheet(item: $editor) { selection in
                    AmountVisibilityGate {
                        switch selection {
                        case .account(let kind): AccountEditor(kind: kind, accounts: snapshot.accounts)
                        case .settings: PlanningEditor(plan: snapshot.plan)
                        case .bill: BillEditor(accounts: snapshot.accounts)
                        case .savings: SavingsGoalEditor()
                        }
                    }
                }
                .onChange(of: snapshot.accounts.isEmpty) { _, empty in
                    if empty { step = .cash }
                }
            }
        }
        .navigationTitle("开账向导")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder private func cash(_ snapshot: LedgerSnapshot) -> some View {
        if !snapshot.accounts.isEmpty {
            Section("已添加的账户") {
                ForEach(snapshot.accounts) { account in
                    accountLine(account, name: account.name, amount: account.balanceFen)
                }
            }
        }
        Section {
            ForEach(AccountKind.cashKinds, id: \.self) { kind in addAccount(kind) }
        } header: {
            Text("至少添加一个现金类账户")
        } footer: {
            Text("支付宝或微信绑定银行卡付款时，添加实际扣款的银行卡。只有钱包里还存着零钱，才需要另记钱包余额。")
        }
        Section("期初余额怎么填") {
            Text("通常选今天的「保存时」，填此刻的实际余额。已包含的收支可补入历史统计，余额不会再变。")
            Text("如果从过去某天开始记账，请填当天零点的余额。当天及之后的流水会计入余额。")
        }
    }

    @ViewBuilder private func credit(_ snapshot: LedgerSnapshot) -> some View {
        if !snapshot.creditAccounts.isEmpty {
            Section("已登记的信用欠款") {
                ForEach(snapshot.creditAccounts) { card in
                    accountLine(card, name: card.name, amount: card.outstandingFen)
                }
            }
        }
        Section {
            addAccount(.payLater)
            addAccount(.creditCard)
        } header: {
            Text("信用账户 · 可跳过")
        } footer: {
            Text("填写开账时尚未归还的欠款，核对账单日、还款日和还款账户。信用额度不计入现金，已有欠款无需再次记为消费。")
        }
    }

    private func addAccount(_ kind: AccountKind) -> some View {
        Button("添加\(kind.title)", systemImage: kind.symbol) { editor = .account(kind) }
            .accessibilityIdentifier("opening.add.\(kind.rawValue)")
    }

    private func accountLine(_ account: some AccountOpening, name: String, amount: Int64) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            PlanValueLine(name, amount: Yuan.format(amount))
            if let seconds = account.openingThrough {
                let date = Date(timeIntervalSince1970: TimeInterval(seconds))
                Text("开账已包含 \(date.formatted(date: .numeric, time: .standard)) 及此前流水")
                    .font(FolioFont.caption).foregroundStyle(.secondary)
            } else {
                Text("从 \(account.openingDay) 零点开始记账").font(FolioFont.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func planning(_ snapshot: LedgerSnapshot) -> some View {
        Section {
            Button {
                editor = .settings
            } label: {
                LabeledContent("发薪周期与生活费", value: cadence(snapshot.plan))
            }
            .accessibilityIdentifier("opening.settings")
            IncomePlansLink(snapshot: snapshot, hidden: false) { editor = .account(.bank) }
        } header: {
            Text("收入安排 · 可跳过")
        } footer: {
            Text("收入不固定时可按未来 30 天滚动规划。预计收入只用于预测，实际到账后才增加可用现金。")
        }
        Section {
            Button("添加固定支出", systemImage: "calendar.badge.plus") { editor = .bill }
                .accessibilityIdentifier("opening.bill")
            LabeledContent("已有待付", value: "\(snapshot.plan.bills.count) 笔")
            Button("新建储蓄目标", systemImage: "target") { editor = .savings }
                .accessibilityIdentifier("opening.savings")
            LabeledContent("储蓄目标", value: "\(snapshot.savings.goals.count) 个")
        } footer: {
            Text("房租等固定支出可开启重复付款。花呗和信用卡还款已纳入计划，无需另加。创建储蓄目标不会自动移走余额。")
        }
    }

    private func cadence(_ plan: CashPlan) -> String {
        switch plan.settings.cadence {
        case .rolling: "滚动 30 天"
        case .monthly(let day): "每月 \(day) 日"
        case .once(let day): plan.window.expiredPayday ? "待更新" : day
        }
    }

    @ViewBuilder private func review(_ snapshot: LedgerSnapshot) -> some View {
        Section("当前账本") {
            PlanValueLine("可用现金", amount: snapshot.cashFen.map { Yuan.format($0) } ?? "待核对")
            PlanValueLine("信用欠款", amount: snapshot.creditDebtFen.map { Yuan.format($0) } ?? "待核对")
            PlanValueLine(
                "本期可支配", amount: snapshot.plan.projection.map { Yuan.format($0.discretionaryFen) } ?? "待核对",
                emphasis: true)
        }
        Section {
            NavigationLink(value: LedgerDestination.ledgerMigration) {
                Label("迁移 iCost 或鲨鱼记账", systemImage: "square.and.arrow.down")
            }
            .accessibilityIdentifier("opening.migrate")
        } footer: {
            Text("按原付款账户匹配旧账。先核对重复项和余额变化，再确认导入。也可以完成开账，稍后再迁移。")
        }
    }

    private func controls(_ snapshot: LedgerSnapshot) -> some View {
        HStack(spacing: 16) {
            if let previous = Step(rawValue: step.rawValue - 1) {
                Button("上一步") { step = previous }
                    .accessibilityIdentifier("opening.previous")
            }
            if let next = Step(rawValue: step.rawValue + 1) {
                Button("下一步") { step = next }
                    .buttonStyle(FolioPrimaryActionStyle(fullWidth: true))
                    .disabled(snapshot.accounts.isEmpty)
                    .accessibilityIdentifier("opening.next")
            } else {
                Button("完成开账") { dismiss() }
                    .buttonStyle(FolioPrimaryActionStyle(fullWidth: true))
                    .accessibilityIdentifier("opening.finish")
            }
        }
        .disabled(session.saving)
        .padding()
        .background(.bar)
    }
}
