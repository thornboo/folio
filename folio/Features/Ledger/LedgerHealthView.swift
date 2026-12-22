import SwiftUI

struct LedgerHealthView: View {
    @Environment(LedgerSession.self) private var session
    @Environment(\.scenePhase) private var phase

    var body: some View {
        AmountVisibilityGate {
            if phase == .active, case .ready(let snapshot) = session.state {
                HealthReport(snapshot: snapshot).id(snapshot.revision)
            }
        }
        .navigationTitle("账本健康检查")
        .navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
    }
}

private struct HealthReport: View {
    let snapshot: LedgerSnapshot
    @State private var report: LedgerHealth?
    @State private var selected: LedgerEntry?

    var body: some View {
        Group {
            if let report {
                List {
                    Section {
                        if report.count == 0 {
                            Label("本次未发现异常或待核对项", systemImage: "checkmark.circle")
                                .foregroundStyle(FolioTheme.positive)
                        } else {
                            Text("\(report.issues.count) 项异常，\(report.reminders.count) 条待核对线索")
                                .font(FolioFont.headline)
                        }
                        NavigationLink("核对账户余额", value: LedgerDestination.balances)
                    } footer: {
                        Text("检查截至 \(snapshot.plan.window.today) 的账本快照。请对照银行或支付平台确认，检查不会更改账本。")
                    }
                    findings(report.issues, title: "账本异常", color: FolioTheme.danger)
                    findings(report.reminders, title: "待核对线索", color: FolioTheme.warning)
                }
                .accessibilityIdentifier("health.report")
            } else {
                ProgressView("正在核对本机账本")
            }
        }
        .task {
            let value = await Self.check(snapshot)
            if !Task.isCancelled { report = value }
        }
        .sheet(item: $selected) { entry in
            AmountVisibilityGate {
                EntryDetail(
                    entry: entry, hidden: false, sources: snapshot.imports.linked[entry.id] ?? [],
                    snapshot: snapshot, onOpenSavings: nil)
            }
        }
    }

    nonisolated private static func check(_ snapshot: LedgerSnapshot) async -> LedgerHealth {
        LedgerHealth(snapshot: snapshot)
    }

    @ViewBuilder
    private func findings(_ items: [LedgerHealth.Finding], title: String, color: Color) -> some View {
        if !items.isEmpty {
            Section(title) {
                ForEach(items) { item in
                    if case .entry(let id) = item.target {
                        Button {
                            selected = snapshot.entries.first { $0.id == id }
                        } label: {
                            row(item, color: color)
                        }
                        .accessibilityHint("查看原始流水")
                    } else if let route = item.target.route {
                        NavigationLink(value: route) { row(item, color: color) }
                    }
                }
            }
        }
    }

    private func row(_ item: LedgerHealth.Finding, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(verbatim: item.title).font(FolioFont.headline).foregroundStyle(color)
            Text(verbatim: item.detail).font(FolioFont.detail).foregroundStyle(FolioTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityIdentifier("health.\(item.kind.rawValue)")
    }
}

extension LedgerHealth.Target {
    fileprivate var route: LedgerDestination? {
        switch self {
        case .balances: .balances
        case .balance(let id): .balance(id)
        case .account(let id): .history(.account(id))
        case .credit(let id): .credit(id)
        case .statement(let id, let bill): .statement(id, bill)
        case .today(let day): .history(.day(day))
        case .entry: nil
        case .funds(let id): .funds(id)
        case .financing(let id): .financingPlan(id)
        case .plan: .plan
        case .imports: .imports
        }
    }
}
