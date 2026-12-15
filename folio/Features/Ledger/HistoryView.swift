import SwiftUI

enum HistoryScope: Hashable {
    case all
    case account(String)
    case day(String)
}

struct HistoryView: View {
    let scope: HistoryScope
    let snapshot: LedgerSnapshot
    let hidden: Bool
    let select: (LedgerEntry) -> Void
    @State private var search = ""

    private var title: String {
        switch scope {
        case .all: "全部账单"
        case .day: "今日账单"
        case .account(let id):
            snapshot.accounts.first { $0.id == id }?.name
                ?? snapshot.creditAccounts.first { $0.id == id }?.name ?? "账户账单"
        }
    }

    private var filtered: [LedgerEntry] {
        snapshot.entries.filter { entry in
            switch scope {
            case .all: break
            case .day(let day):
                guard entry.businessDay == day else { return false }
            case .account(let id):
                guard entry.draft.accountID == id || entry.draft.destinationID == id else { return false }
            }
            let fields = [entry.title, entry.subtitle, entry.kind.title, entry.category ?? "", entry.channel ?? ""]
            return search.isEmpty || fields.contains { $0.localizedCaseInsensitiveContains(search) }
        }
    }

    var body: some View {
        let sections = Dictionary(grouping: filtered, by: \.businessDay)
        List {
            if case .account(let id) = scope, let account = snapshot.accounts.first(where: { $0.id == id }) {
                Section {
                    LabeledContent("当前余额", value: hidden ? "••••" : Yuan.format(account.balanceFen))
                    LabeledContent("开账日期", value: account.openingDay)
                }
            }
            if sections.isEmpty {
                if search.isEmpty {
                    ContentUnavailableView(
                        "还没有账单", systemImage: "list.bullet.rectangle",
                        description: Text("期初余额不计入收支。"))
                } else {
                    ContentUnavailableView.search(text: search)
                }
            }
            ForEach(sections.keys.sorted(by: >), id: \.self) { day in
                Section(day) {
                    ForEach(sections[day] ?? []) { entry in
                        EntryRow(entry: entry, hidden: hidden) { select(entry) }
                            .listRowInsets(.init(top: 0, leading: 16, bottom: 0, trailing: 16))
                    }
                }
            }
        }
        .navigationTitle(title)
        .searchable(text: $search, prompt: "搜索备注、分类、账户或渠道")
    }
}

struct EntryRow: View {
    let entry: LedgerEntry
    let hidden: Bool
    var showTime = false
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            HStack(spacing: 12) {
                Image(systemName: entry.symbol)
                    .font(.title3)
                    .frame(width: 30)
                    .foregroundStyle(entry.isReversed ? Color.secondary : Color.blue)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.title).font(.body.weight(.medium)).lineLimit(1)
                    Text(entry.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    if showTime {
                        Text(entry.localTimeLabel).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 4) {
                    Text(entry.amount(hidden: hidden))
                        .strikethrough(entry.isReversed)
                        .font(.body.weight(.medium)).monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.62)
                    if entry.isReversed {
                        Text("已撤销").font(.caption)
                    }
                }
                .layoutPriority(1)
                Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
            }
            .foregroundStyle(entry.isReversed ? Color.secondary : Color.primary)
            .padding(.vertical, 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(entry.isReversed ? "entry.reversed" : "entry.active")
    }
}

struct EntryDetail: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Environment(LedgerSession.self) private var session
    let entry: LedgerEntry
    let hidden: Bool
    let sources: [ImportEvidence]
    @State private var confirming = false
    @State private var unlinking = false
    @State private var issue: String?
    @State private var request = UUID()

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(spacing: 9) {
                        Image(systemName: entry.symbol)
                            .font(.largeTitle).foregroundStyle(.blue)
                        Text(entry.amount(hidden: hidden))
                            .font(.system(.largeTitle, design: .rounded, weight: .bold))
                            .strikethrough(entry.isReversed)
                            .minimumScaleFactor(0.5).lineLimit(1)
                        Text(entry.isReversed ? "已撤销" : entry.kind.title)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical)
                }
                .listRowBackground(Color.clear)

                Section {
                    LabeledContent(
                        entry.kind == .repayment ? "还款账户" : entry.kind == .transfer ? "转出账户" : "账户",
                        value: entry.accountName)
                    if let name = entry.destinationName {
                        LabeledContent(entry.kind == .repayment ? "信用账户" : "转入账户", value: name)
                    }
                    if let channel = entry.channel { LabeledContent("渠道", value: channel) }
                    if entry.kind == .expense || entry.kind == .income {
                        LabeledContent("分类", value: entry.category ?? "未分类")
                    }
                    LabeledContent("交易时间", value: displayTime(entry.occurredAt))
                    if entry.historical {
                        Label("开账日前的历史收支，不改变当前余额。", systemImage: "clock.arrow.circlepath")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if entry.refundedFen > 0 {
                        LabeledContent("已退款", value: hidden ? "••••" : Yuan.format(entry.refundedFen))
                        LabeledContent(
                            "实际支出", value: hidden ? "••••" : Yuan.format(entry.amountFen - entry.refundedFen))
                    }
                    if BusinessDay.local(entry.occurredAt) != entry.businessDay {
                        LabeledContent("原记账日期", value: entry.businessDay)
                    }
                    if let memo = entry.memo { LabeledContent("备注", value: memo) }
                    if let time = entry.reversedAt {
                        LabeledContent("撤销时间", value: displayTime(time))
                    }
                }
                if !sources.isEmpty {
                    Section("账单来源") {
                        ForEach(sources) { source in
                            SourceLinkRow(source: source, hidden: hidden) {
                                Task {
                                    do {
                                        try await session.save { try await $0.unlinkImport(source, requestID: request) }
                                        dismiss()
                                    } catch { issue = messageForLedgerError(error) }
                                }
                            }
                            .disabled(session.saving)
                        }
                    }
                }
                if let wish = entry.linkedWish {
                    Section {
                        LabeledContent("已实现心愿", value: wish.name)
                    } footer: {
                        Text("如需保留消费并恢复原来的攒钱计划，可在心愿详情中解除关联。")
                    }
                }
                if let link = entry.linkedBill {
                    Section {
                        LabeledContent("已关联待付", value: link.name)
                        LabeledContent("计划付款日", value: link.dueOn)
                        Button("解除关联") { unlinking = true }
                            .accessibilityIdentifier("detail.unlink")
                            .disabled(session.saving || hidden)
                            .confirmationDialog("解除与待付的关联？", isPresented: $unlinking, titleVisibility: .visible) {
                                Button("确认解除") { unlink(link.id) }
                                Button("取消", role: .cancel) {}
                            } message: {
                                Text("保留这笔支出和账户余额，恢复计划中的待付款项。")
                            }
                    }
                }
                if entry.refundedFen > 0 {
                    Section { Text("如需撤销原消费，请先撤销已关联的退款。").foregroundStyle(.secondary).font(.footnote) }
                } else if entry.kind == .expense && entry.statementID != nil {
                    Section {
                        Text("此笔消费已出账。请在对应的信用账单中核对，符合条件时可先撤回出账。")
                            .foregroundStyle(.secondary).font(.footnote)
                    }
                } else if !entry.isReversed {
                    Section {
                        Button("撤销这笔账单", role: .destructive) { confirming = true }
                            .accessibilityIdentifier("detail.undo")
                            .disabled(session.saving || hidden)
                            .confirmationDialog("撤销这笔账单？", isPresented: $confirming, titleVisibility: .visible) {
                                Button("确认撤销", role: .destructive) { reverse() }
                                Button("取消", role: .cancel) {}
                            } message: {
                                if let wish = entry.linkedWish {
                                    Text("将恢复账户余额、心愿「\(wish.name)」和原有预留。此操作只修改本地账本，不会发起退款或转账。")
                                } else {
                                    Text("将恢复相关账户余额并保留原记录。此操作只修改本地账本，不会发起退款或转账。")
                                }
                            }
                    }
                }
            }
            .navigationTitle("账单详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }.disabled(session.saving)
                }
            }
            .alert("未能更新账单", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
                Button("好", role: .cancel) {}
            } message: {
                Text(issue ?? "")
            }
        }
        .interactiveDismissDisabled(session.saving)
    }

    private func displayTime(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale))
    }

    private func unlink(_ billID: String) {
        Task {
            do {
                try await session.save { store in
                    try await store.unlinkBill(id: billID, from: entry.id, requestID: request)
                }
                dismiss()
            } catch { issue = messageForLedgerError(error) }
        }
    }

    private func reverse() {
        Task {
            do {
                try await session.save { store in
                    try await store.reverse(transactionID: entry.id, requestID: request)
                }
                dismiss()
            } catch {
                issue = messageForLedgerError(error)
            }
        }
    }
}
