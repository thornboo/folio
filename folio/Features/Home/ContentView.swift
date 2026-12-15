import SwiftUI

enum LedgerDestination: Hashable {
    case plan
    case wishlist
    case wish(String)
    case imports
    case backup
    case smallSpending(String?)
    case history(HistoryScope)
    case credit(String)
    case statement(String, String)
}

enum LedgerSheet: Identifiable {
    case planningSettings
    case addBill
    case bill(PlannedBill)
    case trial
    case account(AccountKind)
    case settings(String)
    case record(String?)
    case close(String)
    case repay(String, String)
    case detail(LedgerEntry)
    var id: String {
        switch self {
        case .planningSettings: "planning.settings"
        case .addBill: "planning.add"
        case .bill(let bill): "planning.\(bill.id)"
        case .trial: "planning.trial"
        case .account(let kind): "account.\(kind.rawValue)"
        case .settings(let id): "settings.\(id)"
        case .record(let id): "record.\(id ?? "")"
        case .close(let id): "close.\(id)"
        case .repay(_, let id): "repay.\(id)"
        case .detail(let entry): entry.id
        }
    }
}

struct ContentView: View {
    let snapshot: LedgerSnapshot
    @AppStorage("maskAmounts") private var hidden = false
    @AppStorage("smallExpenseLimitFen") private var smallLimit = SmallSpending.defaultLimit
    @State private var route: LedgerSheet?
    @State private var path: [LedgerDestination] = []
    @Environment(\.colorScheme) private var scheme

    private var empty: Bool { snapshot.isEmpty }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    header.padding(.horizontal, 5)
                    BalanceCard(snapshot: snapshot, hidden: hidden, showPlan: { path.append(.plan) }) {
                        if snapshot.accounts.isEmpty {
                            route = .account(.bank)
                        } else if hidden || snapshot.plan.projection == nil {
                            path.append(.plan)
                        } else {
                            route = .trial
                        }
                    }
                    VStack(alignment: .leading, spacing: 24) {
                        if empty {
                            quickStart
                            wishLink
                        } else {
                            today
                            if let summary = try? SmallSpending(
                                entries: snapshot.entries, today: snapshot.plan.window.today,
                                limitFen: Int64(smallLimit)
                            ), !summary.entries.isEmpty {
                                SmallSpendingOverview(summary: summary, hidden: hidden) {
                                    path.append(.smallSpending($0))
                                }
                            }
                            if !snapshot.creditAccounts.isEmpty { creditAccounts }
                            accounts
                            wishLink
                            Button {
                                path.append(.backup)
                            } label: {
                                HStack {
                                    Label("备份与恢复", systemImage: "externaldrive.badge.checkmark")
                                        .fontWeight(.medium)
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
                                }
                                .frame(minHeight: 48).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).accessibilityIdentifier("home.backup")
                        }
                    }
                    .padding(.horizontal, 7)
                }
                .frame(maxWidth: 640)
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 42)
                .frame(maxWidth: .infinity)
            }
            .background {
                if scheme == .dark {
                    Color(red: 0.038, green: 0.047, blue: 0.078).ignoresSafeArea()
                } else {
                    Color(red: 0.955, green: 0.964, blue: 0.99).ignoresSafeArea()
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: LedgerDestination.self) { destination in
                switch destination {
                case .smallSpending(let merchant):
                    SmallSpendingView(snapshot: snapshot, merchant: merchant, hidden: $hidden, limit: $smallLimit) {
                        route = .detail($0)
                    }
                case .imports:
                    ImportCenter(snapshot: snapshot, hidden: $hidden)
                case .backup:
                    BackupCenter(snapshot: snapshot)
                case .wishlist:
                    WishlistView(snapshot: snapshot, hidden: $hidden)
                case .wish(let id):
                    if let wish = snapshot.wishes.first(where: { $0.id == id }) {
                        WishDetail(wish: wish, snapshot: snapshot, hidden: $hidden) { route = .detail($0) }
                    }
                case .plan:
                    PlanView(snapshot: snapshot, hidden: $hidden) { route = $0 }
                case .history(let scope):
                    HistoryView(scope: scope, snapshot: snapshot, hidden: hidden) { route = .detail($0) }
                        .toolbar {
                            if case .all = scope {
                                Button("小额消费", systemImage: "chart.bar") { path.append(.smallSpending(nil)) }
                                    .accessibilityIdentifier("history.small")
                                Button("导入", systemImage: "tray.and.arrow.down") { path.append(.imports) }
                                    .accessibilityIdentifier("history.imports")
                            }
                            if case .account(let id) = scope, snapshot.accounts.contains(where: { $0.id == id }) {
                                Button("设置") { route = .settings(id) }
                                    .accessibilityIdentifier("account.settings")
                            }
                        }
                case .credit(let id):
                    if let card = credit(id) {
                        CreditAccountView(card: card, snapshot: snapshot, hidden: $hidden) { route = $0 }
                    }
                case .statement(let accountID, let statementID):
                    if let card = credit(accountID), let bill = card.statements.first(where: { $0.id == statementID }) {
                        CreditStatementView(
                            card: card, bill: bill, snapshot: snapshot, hidden: $hidden, present: { route = $0 })
                    }
                }
            }
        }
        .sheet(item: $route) { selection in
            switch selection {
            case .planningSettings: PlanningEditor(plan: snapshot.plan)
            case .addBill: BillEditor(accounts: snapshot.accounts)
            case .bill(let bill): BillSettlement(bill: bill, snapshot: snapshot)
            case .trial: PurchaseTrial(snapshot: snapshot)
            case .account(let kind): AccountEditor(kind: kind, accounts: snapshot.accounts)
            case .settings(let id):
                if let card = credit(id) {
                    AccountEditor(kind: card.kind, accounts: snapshot.accounts, credit: card)
                } else if let account = snapshot.accounts.first(where: { $0.id == id }) {
                    AccountEditor(kind: account.kind, accounts: snapshot.accounts, cash: account)
                }
            case .record(let initialID): EntryEditor(snapshot: snapshot, initialID: initialID)
            case .close(let id):
                if let card = credit(id) { StatementEditor(card: card, entries: snapshot.entries) }
            case .repay(let id, let statementID):
                if let card = credit(id), let bill = card.statements.first(where: { $0.id == statementID }) {
                    RepaymentEditor(card: card, bill: bill, accounts: snapshot.accounts)
                }
            case .detail(let entry):
                EntryDetail(entry: entry, hidden: hidden, sources: snapshot.imports.linked[entry.id] ?? [])
            }
        }
    }

    private func credit(_ id: String) -> CreditAccount? {
        snapshot.creditAccounts.first { $0.id == id }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text("folio")
                .font(.system(size: 40, weight: .bold, design: .rounded))
                .tracking(-1.4)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            if empty {
                Button {
                    path.append(.backup)
                } label: {
                    Label("备份与恢复", systemImage: "externaldrive.badge.checkmark")
                        .font(.subheadline.weight(.medium)).frame(minHeight: 44)
                }.accessibilityIdentifier("home.backup")
            } else {
                Button {
                    path.append(.imports)
                } label: {
                    Image(systemName: "tray.and.arrow.down").font(.title3)
                        .frame(width: 45, height: 45).folioGlass()
                }
                .accessibilityLabel("导入账单")
                .accessibilityIdentifier("home.imports")
                Button {
                    route = .record(nil)
                } label: {
                    Image(systemName: "plus").font(.title2)
                        .frame(width: 45, height: 45).folioGlass()
                }
                .accessibilityLabel("记一笔")
                .accessibilityIdentifier("home.newEntry")
                Button {
                    hidden.toggle()
                } label: {
                    Image(systemName: hidden ? "eye.slash" : "eye").font(.title3)
                        .frame(width: 45, height: 45).folioGlass()
                }
                .accessibilityLabel(hidden ? "显示金额" : "隐藏金额")
                .accessibilityIdentifier("home.mask")
            }
        }
        .buttonStyle(.plain)
    }

    private var wishLink: some View {
        Button {
            path.append(.wishlist)
        } label: {
            HStack {
                Label("心愿单", systemImage: "heart").fontWeight(.medium)
                Spacer()
                if !snapshot.wishes.isEmpty {
                    Text("\(snapshot.wishes.count { $0.status.isOpen }) 个进行中")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
            }
            .frame(minHeight: 48).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityIdentifier("home.wishes")
    }

    private var quickStart: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("常用账户").font(.title3.bold()).padding(.bottom, 12)
            ForEach(AccountKind.cashKinds + [.payLater, .creditCard], id: \.self) { kind in
                Divider()
                Button {
                    route = .account(kind)
                } label: {
                    HStack(spacing: 14) {
                        AccountIcon(kind: kind)
                        Text(kind.title).fontWeight(.medium)
                        Spacer()
                        Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 17)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("start.\(kind.rawValue)")
            }
            Divider()
            Text("只需填写名称和余额，无需卡号或登录。")
                .font(.footnote).foregroundStyle(.secondary).padding(.top, 17)
        }
    }

    private var today: some View {
        let day = BusinessDay.local(Date())
        let entries = snapshot.entries.filter { $0.businessDay == day }
        let next = Upcoming.timeline(snapshot.plan).first { snapshot.plan.window.includes($0.day) }
        return VStack(spacing: 0) {
            HStack {
                Text("今天").font(.title2.bold())
                Button("全部账单") { path.append(.history(.all)) }
                    .font(.subheadline.weight(.medium))
                    .frame(minHeight: 40)
                    .accessibilityIdentifier("home.history")
                Spacer()
                Text("支出").font(.subheadline).foregroundStyle(.secondary)
                Text(hidden ? "••••" : Yuan.format(snapshot.todayExpenseFen))
                    .font(.title3.weight(.semibold)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.55)
                    .accessibilityIdentifier("home.spent")
            }
            .padding(.bottom, 14)
            Divider()
            if !snapshot.imports.pending.isEmpty {
                Button {
                    path.append(.imports)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "tray.full").font(.title3).foregroundStyle(.blue).frame(width: 30)
                        Text("待确认账单").fontWeight(.medium)
                        Spacer()
                        Text("\(snapshot.imports.pending.count) 笔").foregroundStyle(.secondary).monospacedDigit()
                        Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 16).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("home.pending")
                Divider()
            }
            if let gap = snapshot.plan.gaps.first, !hidden {
                Button {
                    path.append(.plan)
                } label: {
                    HStack {
                        Label("\(gap.name) 扣款余额不足", systemImage: "exclamationmark.triangle")
                        Spacer()
                        Text("差 \(Yuan.format(gap.amountFen))").monospacedDigit()
                        Image(systemName: "chevron.right").font(.footnote.bold())
                    }.font(.subheadline.weight(.medium)).foregroundStyle(Color.planWarning)
                        .padding(.vertical, 14).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("home.gap")
                Divider()
            }
            if let next {
                pending(next)
                Divider()
            }
            if entries.isEmpty && next == nil {
                Button {
                    route = .record(nil)
                } label: {
                    HStack {
                        Text("今天还没记账").foregroundStyle(Color.secondary)
                        Spacer()
                        Label("记一笔", systemImage: "plus.circle.fill").fontWeight(.medium).foregroundStyle(.blue)
                    }
                    .padding(.vertical, 18)
                    .contentShape(Rectangle())
                }
            } else {
                ForEach(entries.prefix(4)) { entry in
                    EntryRow(entry: entry, hidden: hidden) { route = .detail(entry) }
                    Divider()
                }
                if entries.count > 4 {
                    Button("查看今天的全部账单") { path.append(.history(.day(day))) }.padding(.top, 14)
                }
            }
        }
    }

    private func pending(_ item: Upcoming) -> some View {
        Button {
            guard !hidden else {
                path.append(.plan)
                return
            }
            switch item {
            case .bill(let bill): route = .bill(bill)
            case .debt(let debt):
                guard credit(debt.creditID) != nil else {
                    path.append(.plan)
                    return
                }
                if let id = debt.statementID {
                    path.append(.statement(debt.creditID, id))
                } else {
                    path.append(.credit(debt.creditID))
                }
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: item.symbol).font(.title3.weight(.medium)).foregroundStyle(.blue).frame(width: 30)
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.name).fontWeight(.medium).lineLimit(1)
                    Text(item.timing(on: snapshot.plan.window.today)).font(.caption)
                        .foregroundStyle(item.day < snapshot.plan.window.today ? Color.planWarning : .secondary)
                }
                Spacer(minLength: 4)
                Text(hidden ? "••••" : Yuan.format(item.amount)).monospacedDigit()
                    .fontWeight(.medium).minimumScaleFactor(0.55).lineLimit(1).privacySensitive()
                Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
            }
            .padding(.vertical, 14).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityIdentifier("home.next")
    }

    private var accounts: some View {
        VStack(spacing: 0) {
            HStack {
                Text(snapshot.creditAccounts.isEmpty ? "我的账户" : "现金账户").font(.title3.bold())
                Text(
                    hidden ? "••••••" : (snapshot.accounts.isEmpty ? "未添加" : snapshot.cashFen.map(Yuan.format) ?? "待核对")
                )
                .font(.subheadline.weight(.medium)).monospacedDigit()
                .foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.55)
                .accessibilityIdentifier("home.cash").privacySensitive()
                Spacer()
                Button {
                    route = .account(.bank)
                } label: {
                    Label("添加", systemImage: "plus.circle")
                        .font(.subheadline.weight(.medium)).frame(minHeight: 44)
                }
                .accessibilityIdentifier("home.addAccount")
            }
            .padding(.bottom, 6)
            ForEach(snapshot.accounts) { account in
                Divider()
                Button {
                    path.append(.history(.account(account.id)))
                } label: {
                    HStack(spacing: 12) {
                        AccountIcon(kind: account.kind)
                        Text(account.name).lineLimit(1)
                        Spacer()
                        Text(hidden ? "••••" : Yuan.format(account.balanceFen))
                            .monospacedDigit().fontWeight(.medium)
                            .minimumScaleFactor(0.55).lineLimit(1)
                        Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 17)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("account.\(account.name)")
            }
            Divider()
            if snapshot.creditAccounts.isEmpty {
                Button {
                    route = .account(.payLater)
                } label: {
                    Label("添加花呗或信用卡", systemImage: "creditcard")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 16)
                }
                .accessibilityIdentifier("home.addCredit")
            } else if snapshot.accounts.isEmpty {
                Text("添加现金账户后，就可以登记还款。")
                    .font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 12)
            }
        }
    }

    private var creditAccounts: some View {
        VStack(spacing: 0) {
            HStack {
                Text("信用账户").font(.title3.bold())
                Text(hidden ? "••••••" : snapshot.creditDebtFen.map(Yuan.format) ?? "待核对")
                    .font(.subheadline.weight(.medium)).monospacedDigit()
                    .foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.55)
                    .accessibilityIdentifier("home.debt").privacySensitive()
                Spacer()
                Button {
                    route = .account(.creditCard)
                } label: {
                    Label("添加", systemImage: "plus.circle").font(.subheadline.weight(.medium)).frame(minHeight: 44)
                }.accessibilityIdentifier("home.addCredit")
            }
            ForEach(snapshot.creditAccounts) { card in
                Divider()
                Button {
                    path.append(.credit(card.id))
                } label: {
                    HStack(spacing: 12) {
                        AccountIcon(kind: card.kind)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(card.name).fontWeight(.medium).lineLimit(1)
                            if let bill = card.nextUnpaid {
                                Text("\(bill.dueOn) 应还 \(hidden ? "••••" : Yuan.format(bill.remainingFen))")
                                    .font(.caption).monospacedDigit().lineLimit(2).minimumScaleFactor(0.85)
                                    .foregroundStyle(
                                        bill.isOverdue(on: BusinessDay.local(Date())) ? Color.planWarning : .secondary)
                            } else {
                                Text(card.unbilledFen > 0 ? "未出账" : "已结清").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 4) {
                            Text(hidden ? "••••" : Yuan.format(card.outstandingFen))
                                .monospacedDigit().fontWeight(.medium).lineLimit(1).minimumScaleFactor(0.55)
                            Text("总欠款").font(.caption).foregroundStyle(.secondary)
                        }.layoutPriority(1)
                        Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 14).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityIdentifier("credit.\(card.name)")
            }
            Divider()
        }
    }
}

private struct AccountIcon: View {
    let kind: AccountKind

    var body: some View {
        Image(systemName: kind.symbol)
            .font(.title3.weight(.medium))
            .foregroundStyle(.blue)
            .frame(width: 30)
            .accessibilityHidden(true)
    }
}
