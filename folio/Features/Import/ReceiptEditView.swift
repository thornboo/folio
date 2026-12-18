import SwiftUI

struct ReceiptEditView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State var draft: ReceiptDraft
    let image: ReceiptImage
    let plan: ReceiptPlan
    let accounts: [ImportAccount]
    let update: @MainActor (ReceiptDraft) async throws -> Void
    @State private var amount = ""
    @State private var expanded = false
    @State private var error: String?
    @State private var work: Task<Void, Never>?

    private var item: ImportProposal? { plan.items.first { $0.id == draft.id } }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let preview = UIImage(data: image.jpeg) {
                        DisclosureGroup("核对凭证", isExpanded: $expanded) {
                            Image(uiImage: preview).resizable().scaledToFit().privacySensitive()
                        }
                    }
                    Picker("交易类型", selection: $draft.reading.event) {
                        ForEach(ReceiptEvent.allCases, id: \.self) { Text($0.name).tag($0) }
                    }
                    .onChange(of: draft.reading.event) {
                        draft.category = nil
                        draft.reading.category = nil
                    }
                    LabeledContent("金额") {
                        TextField("元", text: $amount).multilineTextAlignment(.trailing).keyboardType(.decimalPad)
                            .accessibilityIdentifier("receipts.edit.amount")
                    }
                    LabeledContent("商户") {
                        TextField("商户", text: $draft.reading.merchant).multilineTextAlignment(.trailing)
                            .accessibilityIdentifier("receipts.edit.merchant")
                    }
                    DatePicker("交易日期", selection: $draft.reading.date, displayedComponents: .date)
                        .fixedSize(horizontal: false, vertical: true)
                    if !draft.reading.dayOnly {
                        DatePicker("时间", selection: $draft.reading.date, displayedComponents: .hourAndMinute)
                    } else {
                        LabeledContent("时间", value: "凭证未注明")
                    }
                } footer: {
                    Text("修正金额等关键信息后，若与本机识别不一致，导入时会留待核对。")
                }
                .listRowBackground(FolioTheme.card)
                Section {
                    Picker("支付平台", selection: $draft.reading.source) {
                        ForEach(StatementSource.allCases, id: \.self) { Text($0.name).tag($0) }
                    }
                    LabeledContent("收付方式") {
                        TextField("付款或收款方式", text: $draft.reading.method).multilineTextAlignment(.trailing)
                    }
                    Picker(
                        "实际账户",
                        selection: Binding(
                            get: { draft.accountID ?? item?.accountID ?? "" }, set: { draft.accountID = $0 }
                        )
                    ) {
                        Text("待确认").tag("")
                        ForEach(accounts) { Text($0.name).tag($0.id) }
                    }
                    .accessibilityIdentifier("receipts.edit.account")
                    if let kind = draft.reading.kind.ordinary {
                        Picker(
                            "分类",
                            selection: Binding(
                                get: { draft.category ?? item?.category ?? "" }, set: { draft.category = $0 }
                            )
                        ) {
                            Text("未分类").tag("")
                            ForEach(kind.categories, id: \.self) { Text($0).tag($0) }
                        }
                        .accessibilityIdentifier("receipts.edit.category")
                        if let notice = plan.notice(row: draft.id), notice.applies && draft.category == nil {
                            LabeledContent("自动分类", value: notice.category.path)
                            Button("本笔保持未分类") { draft.category = "" }
                        }
                    }
                }
                .listRowBackground(FolioTheme.card)
                Section {
                    if !draft.skipped { Toggle("留待确认", isOn: $draft.deferred) }
                    Toggle("跳过本笔", isOn: $draft.skipped).accessibilityIdentifier("receipts.edit.skip")
                }.listRowBackground(FolioTheme.card)
            }
            .disabled(work != nil)
            .scrollContentBackground(.hidden).folioCanvasBackground()
            .navigationTitle("第 \(draft.id) 张").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(work != nil) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成", action: save)
                        .disabled(work != nil || (!draft.skipped && (Yuan.parse(amount) ?? 0) <= 0))
                        .accessibilityIdentifier("receipts.edit.done")
                }
            }
        }
        .interactiveDismissDisabled(work != nil)
        .onAppear { amount = Yuan.input(draft.reading.amountFen) }
        .onDisappear { work?.cancel() }
        .privacySensitive()
        .opacity(phase == .active ? 1 : 0)
        .accessibilityHidden(phase != .active)
        .alert("无法调整凭证", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(error ?? "")
        }
    }

    private func save() {
        guard work == nil else { return }
        if !draft.skipped, let value = Yuan.parse(amount) { draft.reading.amountFen = value }
        draft.reading.merchant = StatementValues.display(draft.reading.merchant)
        draft.reading.method = StatementValues.display(draft.reading.method)
        work = Task {
            defer { work = nil }
            do {
                try await update(draft)
                dismiss()
            } catch {
                if !Task.isCancelled { self.error = messageForLedgerError(error) }
            }
        }
    }
}
