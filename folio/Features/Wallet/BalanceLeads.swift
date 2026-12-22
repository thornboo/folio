import SwiftUI

/// Ranking only changes the order of these native links. Nothing on this
/// surface can post an entry or an adjustment on behalf of a model.
struct BalanceLeads: View {
    let snapshot: LedgerSnapshot
    let account: BalanceAccount
    let check: BalanceCheck
    let difference: Int64
    let since: Date?
    let present: (LedgerSheet) -> Void
    @State private var leads: [BalanceSuggestion]?
    @State private var rankedIDs = [String]()
    @State private var selected: ImportEvidence?

    var body: some View {
        Section {
            if check.isAdjusted && difference == -check.differenceFen {
                Label("补账金额恰好抵消了原差额，请先核对上方的调整记录。", systemImage: "arrow.uturn.backward.circle")
                    .foregroundStyle(FolioTheme.warning)
            } else if let leads {
                if leads.isEmpty {
                    Text(noEvidence).foregroundStyle(.secondary)
                } else {
                    BalanceModelReview(snapshot: snapshot, checkID: check.id, suggestions: leads, rankedIDs: $rankedIDs)
                    let ordered = rankedIDs.compactMap { id in leads.first { $0.id == id } }
                    ForEach(ordered.count == leads.count ? ordered : leads) { lead in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(label(for: lead.kind)).font(FolioFont.headline)
                            ForEach(lead.entryIDs, id: \.self) { id in
                                if let entry = snapshot.entries.first(where: { $0.id == id }) {
                                    Button {
                                        present(.detail(entry))
                                    } label: {
                                        evidence(
                                            entry.title, date: entry.occurredAt, source: entrySource(entry),
                                            amount: entry.amountFen)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityIdentifier("balance.entry")
                                }
                            }
                            ForEach(lead.evidenceIDs, id: \.self) { id in
                                if let item = snapshot.imports.pending.first(where: { $0.id == id }) {
                                    Button {
                                        selected = item
                                    } label: {
                                        evidence(
                                            cleaned(item.line.merchant) ?? "待核对凭证", date: item.line.date,
                                            source: "待处理 · " + item.source.name, amount: item.line.amountFen)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityIdentifier("balance.evidence")
                                }
                            }
                        }
                    }
                }
            } else {
                ProgressView("正在核对本机账单")
            }
        } header: {
            Text("差额线索")
        } footer: {
            Text("本机只列出有凭证或交易支持的可能原因。点开原记录核实，金额相同也可能是不同的交易。")
        }
        .task(id: snapshot.revision) {
            let found = await Self.match(
                account: account, delta: difference, since: since, cutoff: check.checkedAt,
                entries: snapshot.entries, inbox: snapshot.imports)
            if !Task.isCancelled { leads = found }
        }
        .sheet(item: $selected) { item in
            AmountVisibilityGate { ImportReviewView(event: item, snapshot: snapshot) }
        }
    }

    nonisolated private static func match(
        account: BalanceAccount, delta: Int64, since: Date?, cutoff: Date, entries: [LedgerEntry], inbox: ImportInbox
    ) async -> [BalanceSuggestion] {
        BalanceSuggestion.candidates(
            account: account, differenceFen: delta, since: since, asOf: cutoff, entries: entries, inbox: inbox)
    }

    private var noEvidence: String {
        if account.kind.isCredit {
            return "暂无足够线索。请检查未出账消费、已到账退款、还款和溢缴款是否齐全。"
        }
        return difference < 0
            ? "暂无足够线索。请检查是否漏记支出、转出或还款，或误填了扣除冻结款后的可用余额。"
            : "暂无足够线索。请检查是否漏记收款、转入或退款，或重复记了一笔支出。"
    }

    private func label(for kind: BalanceSuggestion.Kind) -> String {
        switch kind {
        case .missing: "这笔待处理凭证可能漏记了"
        case .duplicate: "两条相近流水可能重复"
        case .amountMismatch: "同一笔交易的金额有变化"
        case .combination: "这两笔合计与差额相符"
        }
    }

    private func entrySource(_ entry: LedgerEntry) -> String {
        let names = (snapshot.imports.linked[entry.id] ?? []).filter { !$0.undone }.map(\.source.name)
        let source = Set(names).sorted().joined(separator: "、")
        return "账本 · " + (source.isEmpty ? entry.channel ?? entry.kind.title : source)
    }

    private func evidence(_ text: String, date: Date, source: String, amount: Int64) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(text).font(FolioFont.detail)
                Text(date.formatted(date: .numeric, time: .standard) + " · " + source)
                    .font(FolioFont.caption).foregroundStyle(.secondary)
            }
            Spacer()
            FolioLedgerAmount(Yuan.format(amount)).font(FolioFont.detail)
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
        }
        .frame(minHeight: FolioLayout.minHit)
        .contentShape(Rectangle())
    }
}
