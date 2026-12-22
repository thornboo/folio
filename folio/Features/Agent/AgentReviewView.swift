import SwiftUI

struct AgentReviewEntry: View {
    let demo: Bool
    var pending = 0
    var ruleCount = 0
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            if demo {
                FolioCard(padding: 0) {
                    FolioLedgerLine(symbol: "sparkles", tint: FolioTheme.accent, disclosure: true) {
                        Text("体验账单整理").font(FolioFont.headline)
                        Text("用四份虚构账单试一试，不会写入你的账本")
                            .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
                    } value: {
                        EmptyView()
                    }
                    .padding(.horizontal, FolioLayout.cardInset)
                }
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles").accessibilityHidden(true)
                    Text("账单整理")
                    if ruleCount > 0 {
                        Text("\(ruleCount) 条分类规则建议").font(FolioFont.caption)
                    }
                    if pending > 0 {
                        Text("\(pending) 笔待核对").font(FolioFont.caption)
                    }
                }
                .font(FolioFont.detail.weight(.medium))
                .foregroundStyle(FolioTheme.accent)
                .frame(minHeight: FolioLayout.minHit)
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(demo ? "agent.demo" : "agent.open")
    }
}

#if DEBUG
    struct AgentDemoView: View {
        @Environment(\.scenePhase) private var phase
        @State private var demo = AgentSession()
        @State private var attempt = 0

        var body: some View {
            AgentReviewView(agent: demo, live: nil, retry: { attempt += 1 })
                .task(id: phase == .active ? attempt : nil) {
                    guard !Task.isCancelled else { return }
                    guard phase == .active else {
                        demo.clear()
                        return
                    }
                    await demo.run(.demo, limitFen: Int64(SmallSpending.defaultLimit))
                }
        }
    }

#endif

struct AgentReviewView: View {
    @Environment(\.scenePhase) private var phase
    @Environment(LedgerSession.self) private var ledger
    @State private var selected: AgentReviewItem?
    @State private var focus: AgentFocus?
    @State private var showsActions = false
    let agent: AgentSession
    let live: LedgerSnapshot?
    let retry: () -> Void
    var demo: (() -> Void)?

    var body: some View {
        // Keep a single sheet presenter when scene privacy replaces the scroll view.
        ZStack {
            if phase != .active {
                Image(systemName: "lock.fill").accessibilityHidden(true)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        switch agent.state {
                        case .ready(let snapshot, let report)
                        where live == nil || live?.revision == snapshot.revision:
                            AgentReviewCards(
                                snapshot: snapshot, report: report, demo: live == nil, selected: $selected,
                                showsActions: $showsActions,
                                open: { selection in
                                    guard phase == .active, live != nil, let binding = ledger.modelBinding else {
                                        return
                                    }
                                    let target = AgentFocus(
                                        revision: snapshot.revision, binding: binding,
                                        reportID: report.reviewID, selection: selection, alias: nil)
                                    do {
                                        try ledger.validateFocus(target)
                                        focus = target
                                    } catch {
                                        retry()
                                    }
                                }
                            )
                            .id(snapshot.revision)
                        case .failed(let reason):
                            ContentUnavailableView {
                                Label("整理已暂停", systemImage: "exclamationmark.circle")
                            } description: {
                                Text(reason == .busy ? "另一个整理任务正在运行，请稍后重试。" : "无法完成本机整理，账本没有改动。")
                            } actions: {
                                Button("重新整理", action: retry).buttonStyle(.borderedProminent)
                                    .accessibilityIdentifier("agent.retry")
                            }
                        case .running(let stage):
                            if let stage, stage.total > 0 {
                                ProgressView("正在核对账单", value: Double(stage.completed), total: Double(stage.total))
                                    .padding()
                            } else {
                                waiting
                            }
                        default:
                            waiting
                        }
                        if live != nil {
                            NavigationLink(value: LedgerDestination.rules) {
                                FolioCard(padding: 16) {
                                    HStack(spacing: 12) {
                                        FolioIconBadge(symbol: "tag", color: FolioTheme.accent, size: 38)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text("自动分类").font(.subheadline.weight(.semibold))
                                            Text(ledger.habits.enabled ? "管理本机建议和已确认的规则" : "按规则整理新支出，也可开启分类习惯学习")
                                                .font(.caption).foregroundStyle(.secondary)
                                        }
                                        Spacer(minLength: 0)
                                        Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(
                                            .tertiary)
                                    }
                                }
                            }
                            .buttonStyle(.plain).accessibilityIdentifier("agent.rules")
                        }
                        if let demo { AgentReviewEntry(demo: true, open: demo) }
                    }
                    .frame(maxWidth: 640)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 32)
                    .frame(maxWidth: .infinity)
                }
                .scrollDismissesKeyboard(.interactively)
                .privacySensitive()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .folioCanvasBackground()
        .navigationTitle(live == nil ? "示例账单" : "账单整理")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if live != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        AmountVisibilityGate { ModelRequestView(mode: .personal) }
                    } label: {
                        Label("AI 建议", systemImage: "sparkles").labelStyle(.titleAndIcon)
                    }
                    .accessibilityIdentifier("agent.ai")
                }
            }
        }
        .onChange(of: phase) {
            if phase == .background { showsActions = false }
        }
        .sheet(isPresented: $showsActions) {
            AmountVisibilityGate {
                AgentActionSheet(personal: live == nil ? nil : ledger, preferences: ledger.preferences)
            }
        }
        .sheet(item: $focus) { AgentFocusSheet(focus: $0) }
        // Keep the native editor mounted while the ledger is saving. If a
        // transaction fails its inline error and the user's edits must survive.
        .sheet(item: $selected) { item in
            AmountVisibilityGate {
                if let live {
                    ImportReviewView(event: item.event, snapshot: live)
                } else {
                    AgentDemoEvidence(item: item)
                }
            }
            .opacity(phase == .active ? 1 : 0)
            .accessibilityHidden(phase != .active)
            .privacySensitive()
        }
    }

    private var waiting: some View {
        ProgressView("正在整理账单").frame(maxWidth: .infinity).padding(.vertical, 50)
    }
}

private struct AgentReviewCards: View {
    let snapshot: LedgerSnapshot
    let report: AgentReport
    let demo: Bool
    @Binding var selected: AgentReviewItem?
    @Binding var showsActions: Bool
    let open: (AgentFocus.Selection) -> Void
    @State private var expanded = false
    @State private var showAllSources = false

    var body: some View {
        Group {
            if report.batches.isEmpty {
                LedgerBanner {
                    Label(demo ? "本机模拟" : "本机整理", systemImage: "sparkles").foregroundStyle(FolioTheme.accent)
                    Text("还没有导入账单").font(.title2.bold())
                    Text("在「账单」里导入文件后，可以在这里核对重复记录和退款。")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            } else {
                summary
            }
            Button {
                showsActions = true
            } label: {
                FolioCard(padding: 14) {
                    HStack(spacing: 12) {
                        FolioIconBadge(symbol: "checklist", color: FolioTheme.accent, size: 36)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(demo ? "试用账本操作" : "整理建议与操作记录").font(.headline)
                            Text(demo ? "在练习账本中分类、关联、确认退款和撤销" : "查看改动，确认后才写入账本")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("agent.actions")
            if !report.batches.isEmpty {
                if !report.findings.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        FolioSectionHeader("核对清单", subtitle: demo ? "点开查看依据" : "点开查看原流水")
                        FolioCard(padding: 0) {
                            LazyVStack(spacing: 0) {
                                ForEach(report.reviewItems(in: snapshot)) { item in
                                    if item.index > 0 { FolioDivider(inset: 64) }
                                    Button {
                                        if !demo && item.finding.proposal != nil {
                                            open(.evidence([item.finding]))
                                        } else {
                                            selected = item
                                        }
                                    } label: {
                                        AgentFindingRow(item: item)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityIdentifier("agent.item.\(item.index)")
                                }
                            }
                        }
                    }
                }
                if !report.sharedExpenses.isEmpty { sharedExpenses }
            }
            if !demo { HabitHighlights() }
            AgentSpendingCard(snapshot: snapshot, report: report, demo: demo) {
                open(report.smallSelection)
            }
        }
    }

    private var summary: some View {
        LedgerBanner {
            HStack {
                Label(demo ? "本机模拟 · 虚构数据" : "本机整理", systemImage: "sparkles")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(FolioTheme.accent)
                Spacer()
                if demo {
                    Text(snapshot.plan.window.today).font(.caption).foregroundStyle(.secondary)
                } else if report.reused > 0 {
                    Text("已恢复进度").font(.caption).foregroundStyle(.secondary)
                        .accessibilityIdentifier("agent.resumed")
                }
            }
            Text(report.findings.isEmpty ? "没有待核对的流水" : "\(report.findings.count) 笔待核对")
                .font(.system(.largeTitle, design: .rounded, weight: .bold))
                .accessibilityIdentifier("agent.pending")
            if !demo && !report.findings.isEmpty {
                let refunds = report.findings.count { $0.kind == .refund }
                let links = report.findings.count { $0.kind == .link }
                let other = report.findings.count - refunds - links
                let parts = [
                    refunds > 0 ? "退款 \(refunds)" : nil,
                    links > 0 ? "疑似重复 \(links)" : nil,
                    other > 0 ? "其他 \(other)" : nil,
                ].compactMap { $0 }
                Text(parts.joined(separator: " · ")).font(.subheadline).foregroundStyle(.secondary)
                    .accessibilityIdentifier("agent.priorities")
            }
            DisclosureGroup(isExpanded: $expanded) {
                VStack(spacing: 10) {
                    ForEach(report.batches, id: \.batch.id) { item in
                        let batch = item.batch
                        LabeledContent(
                            batch.source.name,
                            value: "入账 \(batch.added) · 关联 \(batch.matched) · 待核对 \(item.events.count)")
                    }
                    LabeledContent("导入时", value: "重复 \(report.duplicates) · 跳过 \(report.skipped)")
                }
                .font(.footnote).padding(.top, 6)
            } label: {
                Text("已整理 \(report.batches.count) 份 · 入账 \(report.added) 笔 · 关联 \(report.matched) 笔")
                    .font(.subheadline).foregroundStyle(Color.primary.opacity(0.78))
                    .accessibilityIdentifier("agent.summary")
            }
            .tint(.primary)
            .accessibilityIdentifier("agent.breakdown")
        }
    }

    private var sharedExpenses: some View {
        VStack(alignment: .leading, spacing: 10) {
            FolioSectionHeader("多处记录，只算一次")
            FolioCard(padding: 16) {
                LazyVStack(spacing: 12) {
                    ForEach(report.sharedExpenses.prefix(showAllSources ? report.sharedExpenses.count : 3)) { shared in
                        HStack(spacing: 12) {
                            FolioIconBadge(symbol: "link", color: FolioTheme.positive, size: 36)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(shared.entry.title).font(.body.weight(.medium))
                                Text(shared.sources.map(\.name).joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(Yuan.format(shared.entry.amountFen)).font(.headline).monospacedDigit()
                                .accessibilityIdentifier("agent.shared")
                        }
                    }
                    if report.sharedExpenses.count > 3 {
                        Button(showAllSources ? "收起" : "查看全部 \(report.sharedExpenses.count) 笔") {
                            showAllSources.toggle()
                        }
                    }
                }
            }
        }
    }
}
