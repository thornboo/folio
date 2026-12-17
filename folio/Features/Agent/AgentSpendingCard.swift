import SwiftUI

struct AgentSpendingCard: View {
    let snapshot: LedgerSnapshot
    let report: AgentReport
    let demo: Bool
    let open: () -> Void
    @State private var amount = ""
    @State private var trialAmount: Int64?
    @State private var trial: CashPlan.Trial?
    @State private var failed = false
    @FocusState private var editing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            FolioSectionHeader("收支概览", subtitle: demo ? "示例账本" : "当前账本") {
                if !demo {
                    NavigationLink("财务分析", value: LedgerDestination.analysis(.cash))
                        .font(.subheadline.weight(.semibold))
                        .accessibilityIdentifier("agent.analysis")
                }
            }
            FolioCard {
                VStack(alignment: .leading, spacing: 14) {
                    metric("现金余额", snapshot.cashFen, "agent.cash")
                    metric(demo ? "当日净支出" : "今日净支出", snapshot.todayExpenseFen, "agent.expense")
                    metric("近 30 天小额消费 · \(report.small.entries.count) 笔", report.small.totalFen, "agent.small")
                    if !demo && !report.small.entries.isEmpty {
                        Button("查看小额消费明细", action: open)
                            .font(.subheadline.weight(.medium)).accessibilityIdentifier("agent.openSmall")
                    }
                    if let projection = report.projection {
                        FolioDivider(inset: 0)
                        metric("当前可支配", projection.discretionaryFen, "agent.available")
                        trialForm
                    } else {
                        Text("资金计划暂时无法计算，试算已暂停。").font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .task(id: trialAmount) {
            guard let trialAmount else { return }
            do {
                let result = try await AgentCoordinator.simulate(
                    AgentScenario(amountFen: trialAmount, payment: .cash), in: snapshot)
                guard !Task.isCancelled else { return }
                trial = result
            } catch {
                guard !Task.isCancelled else { return }
                failed = true
            }
        }
        .onChange(of: amount) {
            trialAmount = nil
            trial = nil
            failed = false
        }
    }

    private var trialForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                HStack {
                    Text("¥").foregroundStyle(.secondary)
                    TextField("想花多少钱？", text: $amount)
                        .accessibilityLabel("试算金额")
                        .accessibilityIdentifier("agent.trial.amount")
                        .keyboardType(.decimalPad)
                        .monospacedDigit()
                        .focused($editing)
                }
                .padding(12)
                .background(FolioTheme.cardSecondary, in: .rect(cornerRadius: FolioRadius.control))
                Button("试算") {
                    editing = false
                    trialAmount = Yuan.parse(amount)
                }
                .buttonStyle(.borderedProminent)
                .disabled((Yuan.parse(amount) ?? 0) <= 0)
                .accessibilityIdentifier("agent.trial.run")
            }
            if let trial {
                metric("支付后可支配", trial.projection.discretionaryFen, "agent.trial.remaining")
                if trial.insufficientCash || trial.projection.discretionaryFen < 0 {
                    Text(trial.insufficientCash ? "现金余额不足。" : "这笔支出会超过当前可支配金额。")
                        .font(.footnote).foregroundStyle(FolioTheme.danger)
                }
            } else if failed || (!amount.isEmpty && (Yuan.parse(amount) ?? 0) <= 0) {
                Text("请输入有效的正数金额，最多两位小数。").font(.footnote).foregroundStyle(FolioTheme.danger)
            }
            Text("按现金支付试算，不会新增流水。").font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func metric(_ title: String, _ amount: Int64?, _ id: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(amount.map(Yuan.format) ?? "暂不可用")
                .font(.headline).monospacedDigit().minimumScaleFactor(0.7).lineLimit(1)
                .layoutPriority(1)
                .accessibilityIdentifier(id)
        }
    }
}
