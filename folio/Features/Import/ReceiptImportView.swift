import SwiftUI

struct ReceiptImportView: View {
    @Environment(LedgerSession.self) private var ledger
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    let snapshot: LedgerSnapshot
    @State private var alias: String
    @State private var flow = ReceiptSession()
    @State private var images: [ReceiptImage] = []
    @State private var processing = false
    @State private var useModel = false
    @State private var settings = false
    @State private var automatic = false
    @State private var allowed = Set<String>()
    @State private var single = "30"
    @State private var total = "100"
    @State private var issue: String?
    @State private var task: Task<Void, Never>?
    @State private var editing: ReceiptDraft?
    @State private var inspecting: ReceiptImage?

    init(snapshot: LedgerSnapshot, alias: String) {
        self.snapshot = snapshot
        _alias = State(initialValue: alias)
    }

    private var accounts: [ImportAccount] { ImportAccount.choices(snapshot.accounts, snapshot.creditAccounts) }

    private var service: ModelProfile? {
        guard let binding = ledger.modelBinding, let prefs = ledger.models.settings,
            let profile = prefs.active(in: binding), profile.endpoint.supportsReceiptImages,
            prefs.permission?.allowsReceiptImages == true
        else { return nil }
        return profile
    }

    private var limits: ReceiptLimits? {
        guard automatic, let cap = Yuan.parse(single), let budget = Yuan.parse(total) else { return nil }
        return ReceiptLimits(accounts: allowed, singleFen: cap, totalFen: budget)
    }

    private var canStart: Bool {
        !images.isEmpty && !processing && (!automatic || limits?.valid == true)
            && (!useModel || (service != nil && images.allSatisfy(\.inspected)))
    }

    var body: some View {
        NavigationStack {
            List {
                if flow.busy {
                    progress
                } else if flow.finished {
                    ReceiptResults(
                        plan: flow.plan, saved: flow.saved, accounts: accounts,
                        failures: flow.failures, edit: { editing = $0 })
                } else if let request = flow.request {
                    ReceiptConfirmation(request: request, accounts: accounts, inspecting: $inspecting)
                } else {
                    ReceiptPickerSection(images: $images, busy: $processing, error: $issue, inspecting: $inspecting)
                    recognition.disabled(processing)
                    permission.disabled(processing)
                }
            }
            .id(flow.busy ? 1 : flow.finished ? 2 : flow.request != nil ? 3 : 0)
            .scrollContentBackground(.hidden)
            .folioCanvasBackground()
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) { if !flow.busy { footer } }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(flow.request == nil ? (flow.saved ? "完成" : "关闭") : "返回") {
                        if flow.request != nil {
                            flow.clear(in: ledger)
                        } else {
                            reset()
                            dismiss()
                        }
                    }
                    .disabled(flow.saving)
                    .accessibilityIdentifier("receipts.close")
                }
            }
            .interactiveDismissDisabled(flow.busy)
        }
        .privacySensitive()
        .opacity(phase == .active ? 1 : 0)
        .accessibilityHidden(phase != .active)
        .task {
            try? await ledger.models.reload()
            if !Task.isCancelled, images.isEmpty { useModel = service != nil }
        }
        .onDisappear { reset() }
        .onChange(of: phase) {
            if phase == .background || (phase != .active && (flow.request != nil || flow.busy || flow.finished)) {
                reset()
                dismiss()
            }
        }
        .sheet(isPresented: $settings) {
            NavigationStack {
                ModelSettingsView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button("完成") { settings = false } }
                    }
            }
        }
        .sheet(item: $inspecting) { image in
            if flow.request != nil {
                NavigationStack {
                    if let preview = UIImage(data: image.jpeg) {
                        ScrollView { Image(uiImage: preview).resizable().scaledToFit().privacySensitive() }
                            .opacity(phase == .active ? 1 : 0)
                            .navigationTitle("图片预览").navigationBarTitleDisplayMode(.inline)
                            .toolbar {
                                Button("完成") { inspecting = nil }
                                    .accessibilityIdentifier("receipts.inspect.done")
                            }
                    }
                }
            } else if let index = images.firstIndex(where: { $0.id == image.id }) {
                ReceiptMaskView(image: image, number: index + 1) { masked in
                    guard phase == .active, let current = images.firstIndex(where: { $0.id == image.id }) else {
                        return
                    }
                    images[current] = masked
                }
            }
        }
        .sheet(item: $editing) { draft in
            if let plan = flow.plan, let image = images.first(where: { $0.fingerprint == draft.fingerprint }) {
                ReceiptEditView(
                    draft: draft, image: image, plan: plan, accounts: accounts,
                    update: { value in try await flow.update(value, in: ledger) })
            }
        }
        .alert("图片记账", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(issue ?? "")
        }
    }

    private var title: String {
        if flow.finished { return flow.saved ? "导入结果" : "核对识别结果" }
        if flow.busy { return flow.saving ? "正在入账" : "正在识别" }
        return flow.request == nil ? "图片记账" : "确认本批操作"
    }

    private var recognition: some View {
        Section {
            Picker("识别方式", selection: $useModel) {
                Text("本机识别").tag(false)
                Text("AI 识别").tag(true)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("receipts.mode")
            if useModel {
                if let service {
                    ModelDestinationLabel(profile: service)
                }
                Button {
                    settings = true
                } label: {
                    Label(service == nil ? "设置图片分享权限" : "AI 与隐私", systemImage: "lock.shield")
                }
                .accessibilityIdentifier("receipts.settings")
            }
            DisclosureGroup("账号别名（可选）") {
                TextField("与导出账单的别名保持一致", text: $alias)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityIdentifier("receipts.alias")
            }
        } header: {
            Text("识别方式")
        } footer: {
            if !useModel {
                Text("在本机读取有明确字段的凭证，不会发给模型。看不清的项目会提示核对。")
            } else if service == nil {
                Text("请选择支持识图的模型，在模型服务中打开「允许用于本账本」和「允许发送账单图片」。")
            } else if images.contains(where: { !$0.inspected }) {
                Text("请移除隐私检查未完成的图片，或改用本机识别。")
            } else {
                Text("确认后逐张发送预览图，每张计一次请求，服务商可能收费。本机文字识别结果和账号别名不会发送。")
            }
        }
        .listRowBackground(FolioTheme.card)
    }

    private var permission: some View {
        Section {
            Toggle("本批自动入账", isOn: $automatic)
                .accessibilityIdentifier("receipts.automatic")
            if automatic {
                ForEach(accounts) { account in
                    Button {
                        if !allowed.insert(account.id).inserted { allowed.remove(account.id) }
                    } label: {
                        HStack {
                            Text(account.name).foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: allowed.contains(account.id) ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(allowed.contains(account.id) ? FolioTheme.accent : Color.secondary)
                        }.contentShape(Rectangle())
                    }
                    .accessibilityValue(allowed.contains(account.id) ? "已选" : "未选")
                    .accessibilityIdentifier("receipts.allow.\(account.name)")
                }
                cap("单笔上限", value: $single, id: "single")
                cap("本批总额上限", value: $total, id: "total")
            }
        } header: {
            Text("入账授权")
        } footer: {
            if !automatic {
                Text("识别后先核对，确认导入才会写入账本。")
            } else if allowed.isEmpty {
                Text("请勾选允许入账的账户。不会替你指定付款账户。")
            } else if limits?.valid != true {
                Text("请填写正数，本批总额不能低于单笔上限。")
            } else {
                Text("只记入本机能核实的成功支出。退款、账户不明、可能重复或超出额度的流水进入待确认。仅此一批有效。")
            }
        }
        .listRowBackground(FolioTheme.card)
    }

    private func cap(_ label: String, value: Binding<String>, id: String) -> some View {
        HStack(spacing: 8) {
            Text(label).fixedSize(horizontal: true, vertical: false)
            TextField("元", text: value).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                .accessibilityLabel(label).accessibilityIdentifier("receipts.\(id)")
            Text("元").foregroundStyle(.secondary).fixedSize()
        }
    }

    private var progress: some View {
        Section {
            HStack(spacing: 16) {
                ProgressView()
                Text(flow.saving ? "正在检查并写入账本" : "已处理 \(flow.completed) / \(images.count) 张")
                    .font(.headline).monospacedDigit()
            }.padding(.vertical)
            if !flow.saving {
                Button("停止识别", role: .cancel) { reset() }.accessibilityIdentifier("receipts.cancel")
            }
        } footer: {
            if useModel { Text("停止后不再发送后续图片。已发出的请求可能计费。") }
        }.listRowBackground(FolioTheme.card)
    }

    private var footer: some View {
        VStack(spacing: 10) {
            if let request = flow.request {
                let send = request.remote != nil
                let title = send ? (automatic ? "发送并授权本批入账" : "仅发送这 \(images.count) 张") : "授权本批入账"
                primary(title, id: "send") { run { try await flow.recognize(request.id, in: ledger) } }
            } else if flow.finished {
                if let plan = flow.plan, plan.importCount > 0, !flow.saved {
                    primary("确认导入 \(plan.importCount) 笔", id: "confirm") {
                        run { try await flow.confirm(plan.id, in: ledger) }
                    }
                } else {
                    primary(flow.saved ? "完成" : "重新选择", id: "done") {
                        if flow.saved { dismiss() } else { reset() }
                    }
                }
            } else {
                let title = useModel ? "预览发送内容" : automatic ? "核对本批授权" : "本机识别"
                primary(images.isEmpty ? title : "\(title) · \(images.count) 张", id: "prepare") {
                    do {
                        try flow.prepare(images, in: ledger, alias: alias, remote: useModel, limits: limits)
                        if !useModel && !automatic, let id = flow.request?.id {
                            run { try await flow.recognize(id, in: ledger) }
                        }
                    } catch { issue = message(error) }
                }.disabled(!canStart)
            }
        }
        .disabled(task != nil || phase != .active || ledger.saving)
        .padding(.horizontal, 18).padding(.vertical, 10).background(.bar)
    }

    private func primary(_ title: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).fontWeight(.semibold).frame(maxWidth: .infinity, minHeight: 36)
        }
        .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
        .accessibilityIdentifier("receipts.\(id)")
    }

    private func run(_ operation: @escaping @MainActor () async throws -> Void) {
        guard task == nil else { return }
        task = Task {
            defer { if !Task.isCancelled { task = nil } }
            do {
                try await operation()
                if flow.saved { images = [] }
            } catch {
                if !Task.isCancelled { issue = message(error) }
            }
        }
    }

    private func message(_ error: Error) -> String {
        if let error = error as? RemoteModelError { return RemoteModelError.message(for: error) }
        if error is AgentFailure || error as? ImportError == .stale {
            return "本次授权已失效或账本有变化，请重新核对。"
        }
        return messageForLedgerError(error)
    }

    private func reset() {
        task?.cancel()
        task = nil
        flow.clear(in: ledger)
        images = []
        editing = nil
        inspecting = nil
        allowed = []
        automatic = false
        processing = false
    }
}
