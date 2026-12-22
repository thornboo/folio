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
    @State private var loadingService = true
    @State private var serviceReadFailed = false
    @State private var settings = false
    @State private var posting = PostingOptions()
    private let shared: SharedBatch?
    @State private var issue: String?
    @State private var task: Task<Void, Never>?
    @State private var editing: ReceiptDraft?
    @State private var inspecting: ReceiptImage?

    init(snapshot: LedgerSnapshot, alias: String, shared: SharedBatch? = nil, images: [ReceiptImage] = []) {
        self.shared = shared
        _images = State(initialValue: images)
        self.snapshot = snapshot
        _alias = State(initialValue: alias)
    }

    private var accounts: [ImportAccount] { ImportAccount.choices(snapshot.accounts, snapshot.creditAccounts) }

    private var availability: ReceiptAvailability {
        if loadingService { return .loading }
        if serviceReadFailed { return .unreadable }
        return .check(settings: ledger.models.settings, binding: ledger.modelBinding, imageCount: images.count)
    }

    private var automatic: Bool { posting.automatic }
    private var limits: ReceiptLimits? { posting.limits }

    private var canStart: Bool {
        !images.isEmpty && !processing && (!automatic || limits?.valid == true)
            && (!useModel || (availability.profile != nil && images.allSatisfy(\.inspected)))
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
                    ReceiptPickerSection(
                        images: $images, busy: $processing, error: $issue, inspecting: $inspecting,
                        fromInbox: shared != nil)
                    recognition.disabled(processing)
                    PostingPermission(options: $posting, accounts: accounts).disabled(processing)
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
        .task(id: settings) {
            guard !settings else { return }
            let initial = loadingService
            loadingService = true
            do {
                try await ledger.models.reload()
                serviceReadFailed = false
            } catch {
                guard !Task.isCancelled else { return }
                serviceReadFailed = true
            }
            guard !Task.isCancelled else { return }
            loadingService = false
            if initial && images.isEmpty { useModel = availability.profile != nil }
            if let shared, shared.files.count > images.count {
                issue = "部分图片无法打开，已保留在收件箱中。"
            }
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
                if let service = availability.profile {
                    ModelDestinationLabel(profile: service)
                }
                Button {
                    settings = true
                } label: {
                    Label("AI 与隐私", systemImage: "lock.shield")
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
            } else if let guidance = availability.guidance {
                Text(guidance).accessibilityIdentifier("receipts.availability")
            } else if images.contains(where: { !$0.inspected }) {
                Text("请移除隐私检查未完成的图片，或改用本机识别。")
            } else {
                Text("确认后逐张发送预览图，每张计一次请求，服务商可能收费。本机文字识别结果和账号别名不会发送。")
            }
        }
        .listRowBackground(FolioTheme.card)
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
                    primary(flow.saved ? "完成" : shared == nil ? "重新选择" : "调整识别方式", id: "done") {
                        if flow.saved { dismiss() } else { reset() }
                    }
                }
            } else {
                let title = useModel ? "预览发送内容" : automatic ? "核对本批授权" : shared == nil ? "本机识别" : "核对识别结果"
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
                if flow.saved {
                    images = []
                    if let shared, let plan = flow.plan {
                        let handled = Set(plan.batch.rows.filter { !$0.skipped }.map(\.fingerprint))
                        await ledger.inbox.remove(shared.files.filter { handled.contains($0.digest) })
                    }
                }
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
        if shared == nil { images = [] }
        editing = nil
        inspecting = nil
        posting = PostingOptions()
        processing = false
    }
}
