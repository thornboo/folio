import SwiftUI

struct BudgetEditor: View {
    private enum Cycle: String, CaseIterable {
        case monthly = "自然月"
        case weekly = "自然周"
        case payday = "发薪周期"
        case custom = "自定义日期"
    }

    @Environment(LedgerSession.self) private var session
    @State private var amount: String
    @State private var categoryID: String
    @State private var projectID: String
    @State private var cycle = Cycle.monthly
    @State private var payday = 1
    @State private var start = Date()
    @State private var end = Date()
    @State private var request = UUID()
    @State private var creating = false
    @State private var projectName = ""
    @State private var projectRequest = UUID()
    private let history: BudgetHistory?

    init(snapshot: LedgerSnapshot, draft: BudgetDraft?, history: BudgetHistory?) {
        self.history = history
        _amount = State(initialValue: draft.map { Yuan.input($0.limitFen) } ?? "")
        _categoryID = State(initialValue: draft?.scope.category?.id ?? "")
        _projectID = State(initialValue: draft?.scope.project?.id ?? "")
        if case .monthly(let day) = snapshot.plan.settings.cadence { _payday = State(initialValue: day) }
        if let last = try? BudgetCycle.monthly.period(on: snapshot.plan.window.today).end,
            let date = CreditCycle.date(last)
        {
            _end = State(initialValue: date)
        }
    }

    private var schedule: BudgetCycle {
        switch cycle {
        case .weekly: .weekly
        case .monthly: .monthly
        case .payday: .payday(payday)
        case .custom: .custom(BusinessDay.local(start), BusinessDay.local(end))
        }
    }

    var body: some View {
        if case .ready(let snapshot) = session.state {
            let presets = EntryKind.expense.categories.filter { name in
                !snapshot.expenseCategories.contains { $0.path == name }
            }
            let categories = snapshot.expenseCategories + presets.map(BudgetScope.preset)
            let scope = BudgetScope(
                category: categories.first { $0.id == categoryID },
                project: snapshot.projects.first { $0.id == projectID })
            let valid = (categoryID.isEmpty || scope.category != nil) && (projectID.isEmpty || scope.project != nil)
            let period = try? schedule.period(on: snapshot.plan.window.today)
            let suggestion = try? history?.suggestion(for: scope, cycle: schedule)
            let limit = Yuan.parse(amount) ?? 0
            LedgerForm(title: "新增预算", canSave: valid && limit > 0 && period != nil) {
                Section {
                    Picker("分类", selection: $categoryID) {
                        Text("全部分类").tag("")
                        ForEach(categories) { category in Text(category.path).tag(category.id) }
                    }
                    Picker("项目", selection: $projectID) {
                        Text("不限项目").tag("")
                        ForEach(snapshot.projects) { project in Text(project.name).tag(project.id) }
                    }
                    Button("新建项目", systemImage: "folder.badge.plus") {
                        projectName = ""
                        projectRequest = UUID()
                        creating = true
                    }
                } footer: {
                    Text("一级分类包含其子分类。选择项目后，只统计该项目内符合分类的支出。可在账单详情中指定项目。")
                }
                Section {
                    Picker("周期", selection: $cycle) {
                        ForEach(Cycle.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    if cycle == .payday {
                        Stepper("每月 \(payday) 日起", value: $payday, in: 1...31)
                        Text("短月按月末计算。发薪日只划分周期，不会自动记入收入。").font(.footnote)
                    } else if cycle == .custom {
                        DatePicker("开始", selection: $start, displayedComponents: .date)
                        DatePicker("结束", selection: $end, displayedComponents: .date)
                    }
                } footer: {
                    if let period {
                        Text("\(period.start) 至 \(period.end) · \(period.days) 天")
                    } else {
                        Text("结束日期不能早于开始日期。").foregroundStyle(FolioTheme.danger)
                    }
                }
                Section {
                    AmountInput(text: $amount, id: "budget.amount")
                    if let suggestion, valid {
                        Text(suggestion.reason).font(.footnote).foregroundStyle(FolioTheme.secondaryText)
                        Button("使用建议额度 \(Yuan.format(suggestion.amountFen))") {
                            amount = Yuan.input(suggestion.amountFen)
                        }
                    }
                } header: {
                    Text(scope.title)
                } footer: {
                    Text("保存后会统计整个周期内已记的消费，不扣减可支配金额。")
                }
            } save: { store in
                guard valid else { throw BudgetError.invalidScope }
                try await store.addBudget(
                    .init(cycle: schedule, scope: scope, limitFen: limit), expectedPeriod: period, requestID: request)
            }
            .sheet(isPresented: $creating) {
                LedgerForm(title: "新建项目", canSave: !LedgerProject.normalizedName(projectName).isEmpty) {
                    TextField("项目名称", text: $projectName)
                } save: { store in
                    projectID = try await store.addProject(name: projectName, requestID: projectRequest)
                }
            }
        }
    }
}

struct BudgetModification: Identifiable {
    enum Action {
        case edit
        case accept(BudgetChange)
        case restore, archive

        var title: String {
            switch self {
            case .edit: "修改额度"
            case .accept: "确认本期调整"
            case .restore: "恢复常规额度"
            case .archive: "归档预算"
            }
        }
    }

    let id = UUID()
    let item: BudgetProgress
    let action: Action
}

struct BudgetEditForm: View {
    let modification: BudgetModification
    @State private var amount: String
    @State private var temporary: Bool

    init(modification: BudgetModification) {
        self.modification = modification
        let item = modification.item
        _amount = State(initialValue: Yuan.input(item.limitFen))
        _temporary = State(initialValue: item.isActive && item.budget.cycle.unit != "custom")
    }

    private var edit: LedgerStore.BudgetEdit? {
        switch modification.action {
        case .edit:
            guard let value = Yuan.parse(amount), value > 0 else { return nil }
            return temporary ? .period(value) : .standard(value)
        case .accept(let proposal): return .accept(proposal)
        case .restore: return .restore
        case .archive: return .archive
        }
    }

    var body: some View {
        let item = modification.item
        let title = modification.action.title
        LedgerForm(title: title, canSave: edit != nil, saveTitle: "确认") {
            Section(item.title) {
                LabeledContent("预算周期", value: "\(item.period.start) 至 \(item.period.end)")
                PlanValueLine("已用", amount: Yuan.format(item.spentFen))
                PlanValueLine("当前额度", amount: Yuan.format(item.limitFen))
            }
            Section {
                switch modification.action {
                case .edit:
                    AmountInput(text: $amount, id: "budget.editAmount")
                    if item.isActive && item.budget.cycle.unit != "custom" {
                        Toggle("仅修改本期", isOn: $temporary)
                        Text(temporary ? "下期恢复常规额度。" : "将同时修改本期和此后各期的常规额度。").font(.footnote)
                    }
                case .accept(let change):
                    PlanValueLine("本期调整为", amount: Yuan.format(change.proposedFen), emphasis: true)
                    Text(change.reason).font(.footnote)
                    Text("仅本期生效，可随时恢复常规额度。").font(.footnote)
                case .restore:
                    PlanValueLine("恢复到", amount: Yuan.format(item.budget.standardFen), emphasis: true)
                case .archive:
                    Text("将停止跟踪此预算，保留已有的分类、项目和账单。")
                }
            } footer: {
                Text("本次操作不会改变账户余额或可支配金额。")
            }
        } save: { store in
            guard let edit else { throw BudgetError.invalidAmount }
            try await store.changeBudget(item.budget, edit: edit, requestID: modification.id)
        }
    }
}
