import SwiftUI

struct PostingRulesView: View {
    var defaultInput: PostingInput = .both
    @Environment(LedgerSession.self) private var ledger
    @Environment(\.scenePhase) private var phase
    @State private var book: PostingBook?
    @State private var editor: PostingEditRequest?
    @State private var reload = 0
    @State private var readFailed = false
    @State private var pauseFailed = false
    @State private var busy = false

    private var revision: UUID? {
        if case .ready(let snapshot) = ledger.state { return snapshot.revision }
        return nil
    }

    var body: some View {
        Group {
            if phase != .active {
                Color.clear
            } else if let book {
                rules(book)
            } else if readFailed {
                ContentUnavailableView {
                    Label("暂时无法读取授权", systemImage: "lock")
                } description: {
                    Text("请确认账本已解锁，再试一次。")
                } actions: {
                    Button("重试") { reload += 1 }.accessibilityIdentifier("posting.retry")
                }
            } else {
                ProgressView("正在核对授权")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .folioCanvasBackground()
        .navigationTitle("自动入账")
        .navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
        .task(id: reload) { await refresh() }
        .onChange(of: phase) {
            if phase == .active {
                reload += 1
            } else {
                editor = nil
                book = nil
            }
        }
        .onChange(of: revision) {
            if editor == nil && !busy { reload += 1 }
        }
        .onChange(of: ledger.saving) {
            if !ledger.saving && editor == nil && !busy { reload += 1 }
        }
        .sheet(item: $editor, onDismiss: { reload += 1 }) { request in
            AmountVisibilityGate { PostingRuleEditor(request: request) }
        }
        .alert("未能停用规则", isPresented: $pauseFailed) {
            Button("刷新状态") { reload += 1 }
        } message: {
            Text("规则可能仍在生效。请核对最新状态后重试。")
        }
    }

    private func rules(_ book: PostingBook) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                LedgerBanner {
                    Label("仅在本机识别", systemImage: "iphone")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(FolioTheme.accent)
                    let active = book.rules.count { book.status($0) == .active }
                    Text(active == 0 ? "还没有启用的规则" : "\(active) 条规则已启用")
                        .font(.title2.bold()).accessibilityIdentifier("posting.summary")
                    Text("只处理授权后的支出。同一规则下的所有凭证共用限额。新商户、超额和异常交易留待确认。")
                        .font(.subheadline).foregroundStyle(.secondary)
                    if defaultInput == .notices || book.rules.contains(where: { $0.draft.acceptsNotices }) {
                        Text("请分别允许接收支付平台和银行通知。通知可能伪造，打开 folio 后仅在双方新通知核对一致时自动入账。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if book.rules.contains(where: \.enabled) {
                        Button("全部停用", role: .destructive) { pause(nil, in: book) }
                            .font(.subheadline.weight(.semibold)).frame(minHeight: 44)
                            .accessibilityIdentifier("posting.pauseAll")
                    }
                }
                if !book.trusted {
                    Text("设备时间有变化，自动入账已暂停。请核对时间并重新打开 folio。")
                        .font(.subheadline).foregroundStyle(FolioTheme.danger)
                } else if book.accounts.isEmpty {
                    Label("请先在账本中添加扣款账户。", systemImage: "creditcard").font(.subheadline)
                } else {
                    Button {
                        editor = PostingEditRequest(book: book, previous: nil, defaultInput: defaultInput)
                    } label: {
                        Label("新建规则", systemImage: "plus").font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 34)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("posting.add")
                }
                ForEach(book.rules) { rule in
                    card(rule, in: book)
                }
                Text("额度按北京时间逐日、逐月累计。撤销入账、停用或修改规则都不会清零。恢复备份后需要重新授权。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .frame(maxWidth: 640).padding(16).frame(maxWidth: .infinity)
        }
        .disabled(busy)
        .refreshable { await refresh() }
    }

    private func card(_ rule: StandingRule, in book: PostingBook) -> some View {
        let draft = rule.draft
        let status = book.status(rule)
        let usage = book.usage(for: rule)
        return FolioCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text(draft.merchant ?? "已确认过的商户").font(.headline)
                    Spacer(minLength: 4)
                    Text(status.rawValue).font(.subheadline.weight(.medium))
                        .foregroundStyle(status == .active ? FolioTheme.positive : .secondary)
                        .accessibilityIdentifier("posting.status")
                }
                Text("\(draft.provider.name) · \(rule.accountName) · \(draft.inputLabel)")
                    .font(.subheadline).foregroundStyle(.secondary)
                FolioDivider(inset: 0)
                VStack(alignment: .leading, spacing: 6) {
                    LabeledContent("单笔上限", value: Yuan.format(draft.singleFen))
                    LabeledContent("今日已用", value: "\(Yuan.format(usage.todayFen)) / \(Yuan.format(draft.dailyFen))")
                        .accessibilityIdentifier("posting.today")
                    LabeledContent("本月已用", value: "\(Yuan.format(usage.monthFen)) / \(Yuan.format(draft.monthlyFen))")
                        .accessibilityIdentifier("posting.month")
                }
                .font(.subheadline).monospacedDigit()
                Text(rule.expires.map { "到期时间 \(RuleTime.display($0))" } ?? "授权期限为长期")
                    .font(.footnote).foregroundStyle(.secondary)
                HStack(spacing: 20) {
                    if book.trusted && book.accounts.contains(where: { $0.id == draft.accountID }) {
                        Button(status == .active ? "修改" : "重新授权") {
                            editor = PostingEditRequest(book: book, previous: rule)
                        }
                        .accessibilityIdentifier("posting.edit")
                    }
                    Spacer()
                    if rule.enabled {
                        Button("停用", role: .destructive) { pause(rule, in: book) }
                            .accessibilityIdentifier("posting.pause")
                    }
                }
                .buttonStyle(.borderless).font(.subheadline.weight(.semibold)).frame(minHeight: 44)
            }
        }
    }

    private func refresh() async {
        guard phase == .active, !busy, !ledger.saving else { return }
        let request = reload
        readFailed = false
        do {
            let latest = try await ledger.postingBook()
            guard phase == .active, !Task.isCancelled, !busy, request == reload else { return }
            book = latest
        } catch {
            guard phase == .active, !Task.isCancelled, !busy, request == reload else { return }
            book = nil
            readFailed = true
        }
    }

    private func pause(_ rule: StandingRule?, in book: PostingBook) {
        guard phase == .active, !busy else { return }
        busy = true
        Task {
            do {
                if let rule {
                    try await ledger.pausePosting(rule, in: book)
                } else {
                    try await ledger.pauseAllPosting(in: book)
                }
            } catch { pauseFailed = true }
            busy = false
            reload += 1
        }
    }
}
