import SwiftUI

struct PlanningEditor: View {
    enum PayMode { case rolling, monthly, once }
    enum CostMode { case none, daily, monthly }
    @State private var mode: PayMode
    @State private var day = ""
    @State private var payday: Date
    @State private var emergency: String
    @State private var protect: Bool
    @State private var cost = ""
    @State private var costMode: CostMode = .none
    @State private var request = UUID()
    let tomorrow: Date

    init(plan: CashPlan) {
        let settings = plan.settings
        let calendar = Calendar(identifier: .gregorian)
        tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: Date())) ?? Date()
        let date = CreditCycle.date(plan.window.endExclusive) ?? tomorrow
        _payday = State(initialValue: max(tomorrow, date))
        switch settings.cadence {
        case .monthly(let value):
            _mode = State(initialValue: .monthly)
            _day = State(initialValue: String(value))
        case .once:
            _mode = State(initialValue: plan.window.usesPayday ? .once : .rolling)
        case .rolling:
            _mode = State(initialValue: .rolling)
        }
        _emergency = State(initialValue: settings.emergencyFen == 0 ? "" : Yuan.input(settings.emergencyFen))
        _protect = State(initialValue: settings.reserveFutureCredit)
        if let daily = settings.dailyFloorFen {
            _costMode = State(initialValue: .daily)
            _cost = State(initialValue: Yuan.input(daily))
        } else if let monthly = settings.monthlyFloorFen {
            _costMode = State(initialValue: .monthly)
            _cost = State(initialValue: Yuan.input(monthly))
        }
    }

    private var settings: PlanningSettings? {
        let cadence: PlanningCadence
        switch mode {
        case .monthly:
            guard let fixed = Int(day), (1...31).contains(fixed) else { return nil }
            cadence = .monthly(fixed)
        case .once: cadence = .once(BusinessDay.local(payday))
        case .rolling: cadence = .rolling
        }
        guard let reserve = emergency.isEmpty ? 0 : Yuan.parse(emergency) else { return nil }
        let floor = Yuan.parse(cost)
        guard costMode == .none || (floor ?? 0) > 0 else { return nil }
        return PlanningSettings(
            cadence: cadence, emergencyFen: reserve,
            dailyFloorFen: costMode == .daily ? floor : nil, reserveFutureCredit: protect,
            monthlyFloorFen: costMode == .monthly ? floor : nil)
    }

    var body: some View {
        LedgerForm(title: "计划设置", canSave: settings != nil) {
            Section {
                Picker("发薪方式", selection: $mode) {
                    Text("不固定").tag(PayMode.rolling)
                    Text("每月固定").tag(PayMode.monthly)
                    Text("仅下次").tag(PayMode.once)
                }.pickerStyle(.segmented)
                if mode == .monthly {
                    HStack {
                        Text("每月发薪日")
                        TextField("1 至 31", text: $day).keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing).accessibilityIdentifier("plan.day")
                        Text("日").foregroundStyle(.secondary)
                    }
                    if !day.isEmpty && !(1...31).contains(Int(day) ?? 0) {
                        Text("请填 1 至 31 日。").foregroundStyle(.red).font(.footnote)
                    }
                } else if mode == .once {
                    DatePicker("下次发薪", selection: $payday, in: tomorrow..., displayedComponents: .date)
                }
            } header: {
                Text("收入周期")
            } footer: {
                switch mode {
                case .rolling: Text("从今天起滚动看 30 天，收入实际到账后再计入。")
                case .monthly: Text("算到下次发薪前一天。短月取当月最后一天，工资到账后请记一笔收入。")
                case .once: Text("算到这一天之前。到期后自动改看未来 30 天。")
                }
            }

            Section {
                PlanAmountField(label: "应急金", amount: $emergency, id: "plan.emergency")
                Toggle("预留之后要还的信用消费", isOn: $protect).accessibilityIdentifier("plan.protect")
            } header: {
                Text("提前留出")
            } footer: {
                Text("开启后，花呗和信用卡的普通消费从记账当天就占用可支配金额。关闭后只扣本期要还的款项。应急金留空即为零。")
            }

            Section {
                Picker("基本生活费", selection: $costMode) {
                    Text("不设置").tag(CostMode.none)
                    Text("按天").tag(CostMode.daily)
                    Text("按月").tag(CostMode.monthly)
                }.pickerStyle(.segmented)
                if costMode != .none {
                    PlanAmountField(label: costMode == .daily ? "每天" : "每月", amount: $cost, id: "plan.living")
                }
            } header: {
                Text("基本生活费")
            } footer: {
                Text("用于估算还能额外安排多少钱。今天已记的餐饮和交通可抵今天的生活费，关联待付的支出除外。首页可支配金额不会再扣一次生活费。")
            }
        } save: { store in
            guard let settings else { throw PlanningError.invalidAmount }
            try await store.savePlanning(settings, requestID: request)
        }
    }
}

private struct PlanAmountField: View {
    let label: String
    @Binding var amount: String
    let id: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(label)
                TextField("0.00", text: $amount).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                    .accessibilityLabel(label).accessibilityIdentifier(id)
                Text("元").foregroundStyle(.secondary)
            }
            if !amount.isEmpty && Yuan.parse(amount) == nil {
                Text("请输入有效金额，最多两位小数。").foregroundStyle(.red).font(.footnote)
            }
        }
    }
}
