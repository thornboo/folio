import SwiftUI

/// Edit original shares in fen. The existing purchase remains the only outgoing payment.
struct ExpenseSplitEditor: View {
    private struct Line: Identifiable {
        let id = UUID()
        var kind: ExpensePartKind
        var amount: String
        var name = ""
        var categoryID = ""
        var projectID = ""
        var hasDueDate = false
        var due: Date = Date()

        var fen: Int64? { Yuan.parse(amount) }
    }

    let entry: LedgerEntry
    private let categories: [LedgerCategory]
    private let projects: [LedgerProject]
    private let firstDay: Date
    @State private var lines: [Line]
    @State private var people: Int
    @State private var confirmDivision = false
    @State private var request = UUID()

    init(entry: LedgerEntry, snapshot: LedgerSnapshot) {
        self.entry = entry
        let presets = EntryKind.expense.categories.filter { name in
            !snapshot.expenseCategories.contains { $0.path == name }
        }
        categories = snapshot.expenseCategories + presets.map(BudgetScope.preset)
        projects = snapshot.projects
        let earliest = CreditCycle.date(entry.businessDay) ?? Calendar.current.startOfDay(for: entry.occurredAt)
        firstDay = earliest
        let rows = entry.expenseParts.map { part in
            Line(
                kind: part.kind, amount: Yuan.input(part.amountFen), name: part.name,
                categoryID: part.category?.id ?? "", projectID: part.project?.id ?? "",
                hasDueDate: part.dueOn != nil,
                due: part.dueOn.flatMap { CreditCycle.date($0) } ?? max(earliest, Date()))
        }
        let initial = Line(
            kind: .personal, amount: Yuan.input(entry.amountFen),
            categoryID: entry.classification?.categoryID ?? "", projectID: entry.classification?.projectID ?? "",
            due: max(earliest, Date()))
        _lines = State(initialValue: rows.isEmpty ? [initial] : rows)
        _people = State(initialValue: min(100, max(2, rows.count)))
    }

    private func draft(_ line: Line) -> ExpenseShareDraft? {
        guard let amount = line.fen, amount > 0 else { return nil }
        let name = cleaned(line.name) ?? ""
        if line.kind == .personal {
            let category = categories.first { $0.id == line.categoryID }
            let project = projects.first { $0.id == line.projectID }
            guard line.categoryID.isEmpty || category != nil, line.projectID.isEmpty || project != nil else {
                return nil
            }
            return .init(kind: line.kind, name: name, amountFen: amount, category: category, project: project)
        }
        guard !name.isEmpty else { return nil }
        let due = line.hasDueDate ? BusinessDay.local(line.due) : nil
        if let due, due < entry.businessDay { return nil }
        return .init(kind: line.kind, name: name, amountFen: amount, dueOn: due)
    }

    var body: some View {
        let total = try? lines.reduce(Int64(0)) { try sumFen($0, $1.fen ?? 0) }
        let parts = lines.compactMap { draft($0) }
        let singlePersonal = lines.count == 1 && lines.first?.kind == .personal
        let valid =
            (1...100).contains(lines.count) && !singlePersonal && total == entry.amountFen
            && parts.count == lines.count
        LedgerForm(title: "拆分与分摊", canSave: valid, saveTitle: "保存") {
            summary(total: total)
            Section {
                Stepper("AA 均分 · 含我共 \(people) 人", value: $people, in: 2...100)
                    .accessibilityIdentifier("split.people")
                Button("按人数均分") { confirmDivision = true }
                    .disabled(entry.amountFen < Int64(people))
                    .accessibilityIdentifier("split.divide")
                    .confirmationDialog("重新分配原付款？", isPresented: $confirmDivision, titleVisibility: .visible) {
                        Button("按 \(people) 人均分") { divide() }
                        Button("取消", role: .cancel) {}
                    } message: {
                        Text("会替换当前草稿，第一份由自己承担，其他份额记为代付。余分从第一份起依次分配。")
                    }
            } footer: {
                if entry.amountFen < Int64(people) { Text("均分后每人至少 0.01 元。") }
            }
            ForEach(Array(lines.enumerated()), id: \.element.id) { index, line in
                fields(binding(for: line), number: index + 1, total: total)
            }
            Section {
                Menu {
                    ForEach(ExpensePartKind.allCases, id: \.self) { kind in
                        Button(kind.title) {
                            let available = total.map { entry.amountFen - $0 } ?? 0
                            lines.append(
                                Line(
                                    kind: kind, amount: available > 0 ? Yuan.input(available) : "",
                                    due: max(firstDay, Date())))
                        }
                    }
                } label: {
                    Label("添加一份", systemImage: "plus")
                }
                .accessibilityIdentifier("split.add")
                .disabled(lines.count >= 100)
            } footer: {
                if singlePersonal {
                    Text("可添加分类或项目拆分，也可将整笔改为代付或报销。")
                } else if !valid {
                    Text("每份金额须大于零，合计应与原付款相同。代付和报销还需填写对方名称。")
                }
            }
        } save: { store in
            guard valid else { throw LedgerError.invalidAmount }
            try await store.splitExpense(entry, parts: parts, requestID: request)
        }
        .privacySensitive()
    }

    private func summary(total: Int64?) -> some View {
        Section {
            PlanValueLine("原付款", amount: Yuan.format(entry.amountFen), emphasis: true)
            if entry.refundedFen > 0 {
                PlanValueLine("已退款", amount: Yuan.format(entry.refundedFen))
            }
            if let total {
                let difference = entry.amountFen - total
                PlanValueLine(difference < 0 ? "超出" : "剩余待分", amount: Yuan.format(abs(difference)))
                    .foregroundStyle(difference < 0 ? FolioTheme.danger : FolioTheme.secondaryText)
                    .accessibilityIdentifier("split.remainder")
                if difference == 0 {
                    // A subset of the checked, nonnegative total cannot overflow.
                    let mine = lines.filter { $0.kind == .personal }.reduce(Int64(0)) { $0 + ($1.fen ?? 0) }
                    let personal = max(0, mine - entry.refundedFen)
                    PlanValueLine("个人消费", amount: Yuan.format(personal))
                    PlanValueLine("待收回", amount: Yuan.format(max(0, total - entry.refundedFen - personal)))
                }
            } else {
                Text("分配金额过大，请检查每份金额。").foregroundStyle(FolioTheme.danger)
            }
        } footer: {
            Text("按原付款拆分。退款按顺序先冲减个人份额，再冲减未收回的代付和报销。只有个人消费计入预算，收回款项不计入收入。")
        }
    }

    /// Bind by identity so that removing a row never redirects an active field to its neighbor.
    private func binding(for line: Line) -> Binding<Line> {
        Binding(
            get: { lines.first { $0.id == line.id } ?? line },
            set: { value in
                if let index = lines.firstIndex(where: { $0.id == line.id }) { lines[index] = value }
            })
    }

    private func fields(_ row: Binding<Line>, number: Int, total: Int64?) -> some View {
        let line = row.wrappedValue
        return Section("第 \(number) 份") {
            Picker("归属", selection: row.kind) {
                ForEach(ExpensePartKind.allCases, id: \.self) { kind in Text(kind.title).tag(kind) }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("split.kind.\(number)")
            AmountInput(text: row.amount, id: "split.amount.\(number)")
            if let total {
                let available = entry.amountFen - (total - (line.fen ?? 0))
                if available > 0 && available != line.fen {
                    Button("填入剩余 \(Yuan.format(available))") { row.amount.wrappedValue = Yuan.input(available) }
                }
            }
            if line.kind == .personal {
                TextField("用途（选填）", text: row.name)
                Picker("分类", selection: row.categoryID) {
                    Text("未分类").tag("")
                    ForEach(categories) { Text($0.path).tag($0.id) }
                    if !line.categoryID.isEmpty && !categories.contains(where: { $0.id == line.categoryID }) {
                        Text("分类已停用，请改选").tag(line.categoryID)
                    }
                }
                Picker("项目", selection: row.projectID) {
                    Text("不归入项目").tag("")
                    ForEach(projects) { Text($0.name).tag($0.id) }
                    if !line.projectID.isEmpty && !projects.contains(where: { $0.id == line.projectID }) {
                        Text("项目已停用，请改选").tag(line.projectID)
                    }
                }
            } else {
                TextField(line.kind == .advance ? "对方姓名（必填）" : "报销单位或联系人（必填）", text: row.name)
                    .accessibilityIdentifier("split.name.\(number)")
                Toggle("设置预计收回日", isOn: row.hasDueDate)
                if line.hasDueDate {
                    DatePicker("预计收回日", selection: row.due, in: firstDay..., displayedComponents: .date)
                }
            }
            if lines.count > 1 {
                Button("移除这份", role: .destructive) { lines.removeAll { $0.id == line.id } }
            }
        }
    }

    private func divide() {
        let count = Int64(people)
        guard entry.amountFen >= count else { return }
        let mine = lines.first { $0.kind == .personal }
        let others = lines.filter { $0.kind == .advance }
        let quotient = entry.amountFen / count
        let remainder = entry.amountFen % count
        lines = (0..<people).map { index in
            var line: Line
            if index == 0 {
                line = mine ?? Line(kind: .personal, amount: "", due: max(firstDay, Date()))
            } else if index <= others.count {
                line = others[index - 1]
            } else {
                line = Line(kind: .advance, amount: "", due: max(firstDay, Date()))
            }
            line.amount = Yuan.input(quotient + (Int64(index) < remainder ? 1 : 0))
            return line
        }
    }
}
