import SwiftUI

struct ContentView: View {
    let snapshot: LedgerSnapshot
    @AppStorage("maskAmounts") private var hidden = false
    @State private var route: Editor?
    @State private var path: [HistoryScope] = []
    @Environment(\.colorScheme) private var scheme

    private var empty: Bool { snapshot.accounts.isEmpty }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    header.padding(.horizontal, 5)
                    BalanceCard(snapshot: snapshot, hidden: hidden) {
                        if empty { route = .account(.bank) } else { path.append(.all) }
                    }
                    VStack(alignment: .leading, spacing: 24) {
                        if empty {
                            quickStart
                        } else {
                            today
                            accounts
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
            .navigationDestination(for: HistoryScope.self) { scope in
                HistoryView(scope: scope, snapshot: snapshot, hidden: hidden) { route = .detail($0) }
            }
        }
        .sheet(item: $route) { selection in
            switch selection {
            case .account(let kind):
                AccountEditor(kind: kind)
            case .record:
                EntryEditor(accounts: snapshot.accounts)
            case .detail(let entry):
                EntryDetail(entry: entry, hidden: hidden)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text("folio")
                .font(.system(size: 40, weight: .bold, design: .rounded))
                .tracking(-1.4)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            if empty {
                Label("本地账本", systemImage: "lock.fill")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
            } else {
                Button {
                    route = .record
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

    private var quickStart: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("常用账户").font(.title3.bold()).padding(.bottom, 12)
            ForEach(AccountKind.cashKinds, id: \.self) { kind in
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
        return VStack(spacing: 0) {
            HStack {
                Text("今天").font(.title2.bold())
                Spacer()
                Text("支出").font(.subheadline).foregroundStyle(.secondary)
                Text(hidden ? "••••" : Yuan.format(snapshot.todayExpenseFen))
                    .font(.title3.weight(.semibold)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.55)
                    .accessibilityIdentifier("home.spent")
            }
            .padding(.bottom, 14)
            Divider()
            if entries.isEmpty {
                Button {
                    route = .record
                } label: {
                    HStack {
                        Text("今天还没有账单").foregroundStyle(.secondary)
                        Spacer()
                        Label("记一笔", systemImage: "plus.circle.fill").fontWeight(.medium)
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
                    Button("查看今天的全部账单") { path.append(.day(day)) }.padding(.top, 14)
                }
            }
        }
    }

    private var accounts: some View {
        VStack(spacing: 0) {
            HStack {
                Text("我的账户").font(.title3.bold())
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
                    path.append(.account(account.id))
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
        }
    }

    private enum Editor: Identifiable {
        case account(AccountKind)
        case record
        case detail(LedgerEntry)
        var id: String {
            switch self {
            case .account(let kind): "account.\(kind.rawValue)"
            case .record: "record"
            case .detail(let entry): entry.id
            }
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
