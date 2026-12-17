import SwiftUI

/// This presenter stays outside the transient model response. A successful
/// ledger write invalidates the response, but its receipt must stay visible.
struct AgentFocusSheet: View {
    @Environment(LedgerSession.self) private var ledger
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    let focus: AgentFocus

    var body: some View {
        AmountVisibilityGate {
            if let finding = focus.single, finding.proposal == nil {
                if case .ready(let snapshot) = ledger.state, snapshot.revision == focus.revision,
                    let event = snapshot.imports.pending.first(where: { $0.id == finding.eventID })
                {
                    ImportReviewView(event: event, snapshot: snapshot)
                } else {
                    Color.clear.onAppear { dismiss() }
                }
            } else {
                AgentActionSheet(personal: ledger, preferences: ledger.preferences, focus: focus)
            }
        }
        .privacySensitive()
        .opacity(phase == .active ? 1 : 0)
        .accessibilityHidden(phase != .active)
        .onChange(of: phase) { if phase != .active { dismiss() } }
    }
}

struct AgentFocusPanel: View {
    let focus: AgentFocus
    let book: AgentActionBook
    let propose: ([AgentChange]) -> Void
    @State private var selected: AgentReviewItem?
    @State private var detail: LedgerEntry?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch focus.selection {
            case .evidence(let findings):
                let items = AgentReport.reviewItems(findings, in: book.snapshot)
                FolioSectionHeader("逐笔核对", subtitle: "\(items.count) 笔")
                FolioCard(padding: 0) {
                    LazyVStack(spacing: 0) {
                        ForEach(items) { item in
                            if item.index > 0 { FolioDivider(inset: 64) }
                            Button {
                                if let proposal = item.finding.proposal {
                                    propose([proposal])
                                } else {
                                    selected = item
                                }
                            } label: {
                                AgentFindingRow(item: item)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("focus.item.\(item.index)")
                        }
                    }
                }
            case .spending(let merchant, let ids, let total):
                spending(merchant, ids: ids, total: total)
            }
        }
        .sheet(item: $selected) { item in
            AmountVisibilityGate { ImportReviewView(event: item.event, snapshot: book.snapshot) }
        }
        .sheet(item: $detail) { entry in
            AmountVisibilityGate {
                EntryDetail(
                    entry: entry, hidden: false, sources: book.snapshot.imports.linked[entry.id] ?? [],
                    snapshot: book.snapshot, onOpenSavings: nil)
            }
        }
    }

    @ViewBuilder
    private func spending(_ merchant: String?, ids: Set<String>, total: Int64) -> some View {
        let entries = book.snapshot.entries.filter { ids.contains($0.id) }
        LedgerBanner {
            Text(merchant ?? "全部小额消费").font(.headline).accessibilityIdentifier("focus.merchant")
            Text(Yuan.format(total))
                .font(.system(.largeTitle, design: .rounded, weight: .bold))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
                .accessibilityIdentifier("focus.total")
            Text("近 30 天 · \(entries.count) 笔 · 已扣除退款")
                .font(.subheadline).foregroundStyle(.secondary)
        }
        if book.expenses.contains(where: { ids.contains($0.id) }) && !book.snapshot.expenseCategories.isEmpty {
            NavigationLink(value: AgentActionRoute.classify) {
                Label("整理这些支出的分类", systemImage: "tag").frame(maxWidth: .infinity, minHeight: 32)
            }
            .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
            .accessibilityIdentifier("focus.classify")
        }
        FolioSectionHeader("消费明细", subtitle: "点开查看原账单")
        FolioCard(padding: 0) {
            LazyVStack(spacing: 0) {
                ForEach(entries) { entry in
                    if entry.id != entries.first?.id { FolioDivider(inset: 64) }
                    EntryRow(entry: entry, hidden: false, showTime: true) { detail = entry }
                        .padding(.horizontal, 14)
                }
            }
        }
    }
}
