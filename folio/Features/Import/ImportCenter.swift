import SwiftUI
import UniformTypeIdentifiers

struct ImportCenter: View {
    @Environment(LedgerSession.self) private var session
    let snapshot: LedgerSnapshot
    @Binding var hidden: Bool
    @State private var source: StatementSource?
    @State private var alias = ""
    @State private var showPicker = false
    @State private var reading: Task<Void, Never>?
    @State private var preview: ImportPreview?
    @State private var review: ImportEvidence?
    @State private var showAll = false
    @State private var issue: String?

    private var inbox: ImportInbox { snapshot.imports }
    private static let types: [UTType] = [
        .commaSeparatedText, .tabSeparatedText, UTType(filenameExtension: "xlsx"),
    ].compactMap { $0 }

    var body: some View {
        List {
            if hidden {
                ContentUnavailableView {
                    Label("金额已隐藏", systemImage: "eye.slash")
                } description: {
                    Text("显示金额后可以预览、核对和撤销导入。")
                } actions: {
                    Button("显示金额") { hidden = false }.buttonStyle(.borderedProminent)
                }
                .listRowBackground(Color.clear)
            } else {
                if !inbox.pending.isEmpty { pending }
                input
                if !inbox.batches.isEmpty {
                    Section("导入记录") {
                        ForEach(inbox.batches) { batch in
                            ImportBatchRow(batch: batch) { issue = $0 }
                        }
                    }
                }
                help
            }
        }
        .navigationTitle("账单导入")
        .navigationBarTitleDisplayMode(.large)
        .scrollDismissesKeyboard(.interactively)
        .toolbar { CreditVisibilityButton(hidden: $hidden).disabled(reading != nil || session.saving) }
        .disabled(reading != nil || session.saving)
        .fileImporter(isPresented: $showPicker, allowedContentTypes: Self.types) { result in
            switch result {
            case .success(let url): read(url)
            case .failure(let error):
                if (error as? CocoaError)?.code != .userCancelled { issue = ImportError.access.errorDescription }
            }
        }
        .sheet(item: $preview) { initial in
            ImportPreviewView(initial: initial, snapshot: snapshot)
        }
        .sheet(item: $review) { event in
            ImportReviewView(event: event, snapshot: snapshot)
        }
        .alert("未能处理账单", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(issue ?? "")
        }
        .onDisappear { reading?.cancel() }
    }

    private var pending: some View {
        Section {
            ForEach(inbox.pending.prefix(showAll ? inbox.pending.count : 3)) { event in
                Button {
                    review = event
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: event.line.symbol)
                            .font(.title3).foregroundStyle(.blue).frame(width: 26)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(event.line.merchant).fontWeight(.medium).lineLimit(1)
                            Text(event.reason?.title ?? "核对账单")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 4)
                        VStack(alignment: .trailing, spacing: 5) {
                            Text(Yuan.format(event.line.amountFen)).monospacedDigit()
                                .lineLimit(1).minimumScaleFactor(0.65).fontWeight(.medium)
                            Text(event.source.name + " · " + event.line.shortDay).font(.caption).foregroundStyle(
                                .secondary)
                        }.layoutPriority(1)
                        Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 4).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("imports.review.\(event.line.merchant)")
            }
            if inbox.pending.count > 3 {
                Button(showAll ? "收起" : "查看全部 \(inbox.pending.count) 笔") { showAll.toggle() }
            }
        } header: {
            Text("待确认 · \(inbox.pending.count) 笔")
        } footer: {
            Text("待确认的流水暂不改变余额和收支。")
        }
    }

    private var input: some View {
        Section {
            Picker("账单来源", selection: $source) {
                Text("自动识别").tag(nil as StatementSource?)
                ForEach(StatementSource.allCases, id: \.self) { Text($0.name).tag(Optional($0)) }
            }.accessibilityIdentifier("imports.source")
            DisclosureGroup(cleaned(alias).map { "来源别名 · \($0)" } ?? "同平台有多个账号？") {
                TextField("来源别名，例如个人、家庭", text: $alias)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityIdentifier("imports.alias")
                Text("一般留空。同一平台有多个账号时，每次导入同一账号请用相同别名。无需填写账号或卡号。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Button(action: choose) {
                HStack {
                    if reading != nil { ProgressView().tint(.white) } else { Image(systemName: "folder") }
                    Text(reading == nil ? "选择账单文件" : "正在读取").fontWeight(.semibold)
                }
                .frame(maxWidth: .infinity, minHeight: 36)
            }
            .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
            .padding(.vertical, 4)
            .accessibilityIdentifier("imports.choose")
        } header: {
            Text("从文件导入")
        } footer: {
            Label("仅在本机处理，确认导入后才会写入账本。", systemImage: "lock.fill")
        }
    }

    private var help: some View {
        Section("导入说明") {
            DisclosureGroup("如何准备账单文件？") {
                Text(
                    "支付宝、微信支付请选择个人对账文件。先解压邮件附件，再选择 CSV、TSV 或 XLSX。每份最多 16 MB、10,000 笔。Excel 只读取首张有内容的可见工作表，含公式或加密的文件请改用 CSV。"
                )
            }
            DisclosureGroup("云闪付和银行支持哪些列？") {
                Text("可手选来源，使用通用表头。建议依次提供交易时间、商户、收支、金额、支付方式、交易状态、流水号。金额单位为元，时间可用 2025-01-02 09:30:00 这样的格式。")
            }
            DisclosureGroup("如何避免重复扣款？") {
                Text("请为每种支付方式选择实际使用的卡或钱包。相同订单会跳过，有把握的跨平台流水只关联一次。开账日要填当天开始时的余额。更早的现金收支可以只补历史，不改变余额。")
            }
        }
    }

    private func choose() {
        #if DEBUG
            // Isolated UI tests use the same file reader without depending on the system picker's last folder.
            let env = ProcessInfo.processInfo.environment
            if env["FOLIO_TEST_LEDGER"].flatMap(UUID.init(uuidString:)) != nil,
                let fixture = env["FOLIO_TEST_STATEMENT"], let data = Data(base64Encoded: fixture)
            {
                let url = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).csv")
                do {
                    try data.write(to: url, options: .withoutOverwriting)
                    read(url, testCopy: true)
                } catch { issue = ImportError.access.errorDescription }
                return
            }
        #endif
        showPicker = true
    }

    private func read(_ url: URL, testCopy: Bool = false) {
        let selected = source
        let scope = alias
        reading = Task {
            defer {
                #if DEBUG
                    if testCopy { try? FileManager.default.removeItem(at: url) }
                #endif
                reading = nil
            }
            do {
                let statement = try await StatementReader.read(url, preferredSource: selected, alias: scope)
                let proposal = try await session.previewImport(statement, options: .init())
                guard !Task.isCancelled else { return }
                preview = proposal
            } catch {
                if !Task.isCancelled { issue = messageForLedgerError(error) }
            }
        }
    }
}

private struct ImportBatchRow: View {
    @Environment(LedgerSession.self) private var session
    let batch: ImportBatch
    let onFailure: (String) -> Void
    @State private var confirming = false
    @State private var request = UUID()

    var body: some View {
        DisclosureGroup {
            if batch.undone {
                Text(batch.retained > 0 ? "保留 \(batch.retained) 笔已有其他来源或已核销的账单。" : "这次导入已撤销。")
                    .font(.subheadline).foregroundStyle(.secondary)
            } else {
                LabeledContent("已入账", value: "\(batch.added) 笔")
                LabeledContent("关联已有", value: "\(batch.matched) 笔")
                LabeledContent("待确认", value: "\(batch.pending) 笔")
                LabeledContent("已忽略", value: "\(batch.ignored) 笔")
                LabeledContent("重复 / 跳过", value: "\(batch.duplicate) / \(batch.skipped) 笔")
                Button("撤销这次导入", role: .destructive) { confirming = true }
                    .accessibilityIdentifier("imports.undo")
                    .confirmationDialog("撤销这次导入？", isPresented: $confirming, titleVisibility: .visible) {
                        Button("确认撤销", role: .destructive) {
                            Task {
                                do {
                                    try await session.save { try await $0.undoImport(batch.id, requestID: request) }
                                } catch { onFailure(messageForLedgerError(error)) }
                            }
                        }
                        Button("取消", role: .cancel) {}
                    } message: {
                        Text("撤销本批独立新增的账单，保留已有账单、其他来源证实的记录、已出账或已核销的消费。操作历史会保留。")
                    }
            }
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(batch.source.name).fontWeight(.medium)
                    Text(batch.createdAt, format: .dateTime.month().day().hour().minute().second())
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(batch.undone ? "已撤销" : "入账 \(batch.added) · 待确认 \(batch.pending)")
                    .foregroundStyle(.secondary).font(.subheadline).monospacedDigit()
            }.padding(.vertical, 3).accessibilityIdentifier("imports.batch.\(batch.source.rawValue)")
        }
    }
}
