import SwiftUI

struct WishEditor: View {
    let wish: Wish?
    let onCreate: ((String) -> Void)?
    @State private var name: String
    @State private var amount: String
    @State private var priority: WishPriority
    @State private var hasDay: Bool
    @State private var target: Date
    @State private var cooling: Bool
    @State private var days: Int
    @State private var link: String
    @State private var note: String
    @State private var request = UUID()

    init(wish: Wish? = nil, initialFen: Int64? = nil, onCreate: ((String) -> Void)? = nil) {
        self.wish = wish
        self.onCreate = onCreate
        let input = wish?.draft
        let waiting = wish?.cooling(at: Date()) == true
        _name = State(initialValue: input?.name ?? "")
        _amount = State(initialValue: (input?.targetFen ?? initialFen).map(Yuan.input) ?? "")
        _priority = State(initialValue: input?.priority ?? .normal)
        let day = input?.targetDay.flatMap { CreditCycle.date($0) }
        _hasDay = State(initialValue: day != nil)
        _target = State(initialValue: day ?? Date())
        _cooling = State(initialValue: waiting)
        _days = State(initialValue: waiting ? 0 : 1)
        _link = State(initialValue: input?.productURL ?? "")
        _note = State(initialValue: input?.note ?? "")
    }

    private var draft: WishDraft {
        let end = days == 0 ? wish?.draft.coolingUntil : Date().addingTimeInterval(Double(days) * 86400)
        return WishDraft(
            name: name, targetFen: Yuan.parse(amount) ?? 0, priority: priority,
            targetDay: hasDay ? BusinessDay.local(target) : nil, productURL: link, note: note,
            coolingUntil: cooling ? end : nil)
    }

    private var issue: String? {
        guard !name.isEmpty, !amount.isEmpty else { return nil }
        do {
            let checked = try draft.validated()
            if checked.targetFen < (wish?.reservedFen ?? 0) { return WishError.overTarget.errorDescription }
            return nil
        } catch { return messageForLedgerError(error) }
    }

    var body: some View {
        LedgerForm(
            title: wish == nil ? "添加心愿" : "编辑心愿",
            canSave: !name.isEmpty && !amount.isEmpty && issue == nil, saveTitle: wish == nil ? "收藏" : "保存"
        ) {
            Section {
                TextField("心愿名称，例如耳机或旅行", text: $name).accessibilityIdentifier("wish.name")
                AmountInput(text: $amount, id: "wish.amount")
            } header: {
                Text("目标金额")
            } footer: {
                if let issue {
                    Text(issue).foregroundStyle(Color.planWarning)
                } else if wish == nil {
                    Text("收藏时不预留资金，也不会生成支出。")
                } else if let wish, wish.reservedFen > 0 {
                    Text("已攒 \(Yuan.format(wish.reservedFen))，修改目标不会改变预留。")
                }
            }
            Section {
                Picker("优先级", selection: $priority) {
                    ForEach(WishPriority.allCases, id: \.self) { Text($0.title).tag($0) }
                }.accessibilityIdentifier("wish.priority")
                Toggle("设定目标日期", isOn: $hasDay).accessibilityIdentifier("wish.hasDate")
                if hasDay { DatePicker("目标日期", selection: $target, displayedComponents: .date) }
            }
            Section {
                Toggle("购买冷静期", isOn: $cooling).accessibilityIdentifier("wish.cooling")
                if cooling {
                    Picker("等待时间", selection: $days) {
                        if let end = wish?.draft.coolingUntil, days == 0 || end > Date() {
                            Text("保留至 \(end.ledgerTime)").tag(0)
                        }
                        Text("24 小时").tag(1)
                        Text("3 天").tag(3)
                        Text("7 天").tag(7)
                    }.accessibilityIdentifier("wish.duration")
                }
            } footer: {
                Text("开启后仍可攒钱，冷静期结束后才能在心愿里登记购买。可随时关闭。")
            }
            Section("更多信息") {
                TextField("商品链接（选填）", text: $link).keyboardType(.URL)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityIdentifier("wish.url")
                TextField("备注（选填）", text: $note, axis: .vertical).lineLimit(2...5)
                    .accessibilityIdentifier("wish.note")
            }
        } save: { store in
            if let wish {
                try await store.editWish(wish, to: draft, requestID: request)
            } else {
                try await store.addWish(draft, requestID: request)
                onCreate?(name)
            }
        }
    }
}
