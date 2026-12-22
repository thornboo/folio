import SwiftUI

struct SavingsGoalEditor: View {
    private enum Schedule { case none, fixed, percentage }

    let goal: SavingsGoal?
    @State private var name: String
    @State private var target: String
    @State private var hasDate: Bool
    @State private var date: Date
    @State private var schedule: Schedule
    @State private var monthly: String
    @State private var percent: String
    @State private var paused: Bool
    @State private var request = UUID()

    init(goal: SavingsGoal? = nil, suggestedTarget: Int64? = nil) {
        self.goal = goal
        let draft = goal?.draft
        let day = draft?.targetDay.flatMap { CreditCycle.date($0) }
        _name = State(initialValue: draft?.name ?? "")
        _target = State(initialValue: (draft?.targetFen ?? suggestedTarget).map(Yuan.input) ?? "")
        _hasDate = State(initialValue: day != nil)
        _date = State(initialValue: day ?? Date())
        _schedule = State(
            initialValue: draft?.monthlyFen != nil ? .fixed : (draft?.incomePercent != nil ? .percentage : .none))
        _monthly = State(initialValue: draft?.monthlyFen.map(Yuan.input) ?? "")
        _percent = State(initialValue: draft?.incomePercent.map(String.init) ?? "")
        _paused = State(initialValue: draft?.paused ?? false)
    }

    private var draft: SavingsDraft {
        SavingsDraft(
            name: name,
            targetFen: target.isEmpty ? nil : Yuan.parse(target) ?? 0,
            targetDay: hasDate ? BusinessDay.local(date) : nil,
            monthlyFen: schedule == .fixed ? Yuan.parse(monthly) ?? 0 : nil,
            incomePercent: schedule == .percentage ? Int(percent) ?? 0 : nil,
            paused: schedule != .none && paused)
    }

    private var issue: String? {
        guard !name.isEmpty else { return nil }
        do {
            let checked = try draft.validated()
            if let target = checked.targetFen, target < (goal?.reservedFen ?? 0) {
                return SavingsError.overTarget.errorDescription
            }
            return nil
        } catch { return messageForLedgerError(error) }
    }

    var body: some View {
        LedgerForm(title: goal == nil ? "新建储蓄目标" : "编辑储蓄目标", canSave: !name.isEmpty && issue == nil) {
            Section {
                TextField("目标名称，例如长期储蓄", text: $name)
                    .accessibilityIdentifier("savings.name")
                amountField("目标金额", text: $target, id: "savings.target", placeholder: "选填")
                Toggle("设定目标日期", isOn: $hasDate).accessibilityIdentifier("savings.hasDate")
                if hasDate {
                    DatePicker("目标日期", selection: $date, displayedComponents: .date)
                        .accessibilityIdentifier("savings.date")
                }
            } header: {
                Text("储蓄目标")
            } footer: {
                if let goal, goal.reservedFen > 0 {
                    Text("已存 \(Yuan.format(goal.reservedFen))。调整目标金额不会改变已存余额。")
                        .monospacedDigit().privacySensitive()
                } else {
                    Text("只填名称就能开始存钱。留空目标金额，可以一直存下去。")
                }
            }
            Section {
                Picker("每月计划", selection: $schedule) {
                    Text("不设置").tag(Schedule.none)
                    Text("固定金额").tag(Schedule.fixed)
                    Text("收入比例").tag(Schedule.percentage)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("savings.schedule")
                if schedule == .fixed {
                    amountField("每月存入", text: $monthly, id: "savings.monthly", placeholder: "0.00")
                } else if schedule == .percentage {
                    HStack {
                        Text("到账收入的")
                        TextField("1 至 100", text: $percent)
                            .keyboardType(.numberPad).multilineTextAlignment(.trailing)
                            .monospacedDigit().privacySensitive()
                            .accessibilityLabel("收入比例").accessibilityIdentifier("savings.percent")
                        Text("%").foregroundStyle(FolioTheme.secondaryText)
                    }
                }
                if schedule != .none, goal != nil {
                    Toggle("暂停每月建议", isOn: $paused).accessibilityIdentifier("savings.paused")
                }
            } header: {
                Text("每月计划")
            } footer: {
                if let issue {
                    Text(issue).foregroundStyle(FolioTheme.warning)
                } else if schedule == .none {
                    Text("按自己的节奏存入，随时可以设置计划。")
                } else if schedule == .percentage {
                    Text("按本月已到账收入计算，账户间转账不计入。每次存入都由你确认。")
                } else {
                    Text("每月留足待付和基本生活费后，再建议可以存多少钱。每次存入都由你确认。")
                }
            }
        } save: { store in
            if let goal {
                try await store.editSavingsGoal(goal, to: draft, requestID: request)
            } else {
                _ = try await store.addSavingsGoal(draft, requestID: request)
            }
        }
    }

    private func amountField(_ label: String, text: Binding<String>, id: String, placeholder: String) -> some View {
        HStack {
            Text(label)
            TextField(placeholder, text: text)
                .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                .monospacedDigit().privacySensitive()
                .accessibilityLabel(label).accessibilityIdentifier(id)
            Text("元").foregroundStyle(FolioTheme.secondaryText)
        }
    }
}
