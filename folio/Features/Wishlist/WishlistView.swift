import SwiftUI

struct WishlistView: View {
    let snapshot: LedgerSnapshot
    @Binding var hidden: Bool
    @State private var creating = false
    @State private var settings = false

    var body: some View {
        ScrollView {
            WishlistContent(
                snapshot: snapshot,
                hidden: $hidden,
                creating: $creating,
                onOpenSettings: { settings = true }
            )
            .frame(maxWidth: FolioLayout.maxContentWidth)
            .padding(.horizontal, FolioLayout.pageInset)
            .padding(.top, 10)
            .padding(.bottom, 32)
            .frame(maxWidth: .infinity)
        }
        .folioCanvasBackground()
        .navigationTitle("心愿单")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            CreditVisibilityButton(hidden: $hidden)
            Button("添加心愿", systemImage: "plus") { creating = true }
                .accessibilityIdentifier("wishes.add")
        }
        .sheet(isPresented: $creating) { WishEditor() }
        .sheet(isPresented: $settings) {
            AmountVisibilityGate { PlanningEditor(plan: snapshot.plan) }
        }
    }
}

struct WishlistContent: View {
    private struct Review: Identifiable {
        let id = UUID()
        let snapshot: LedgerSnapshot
        let proposal: WishAllocation
    }

    let snapshot: LedgerSnapshot
    @Binding var hidden: Bool
    @Binding var creating: Bool
    let onOpenSettings: () -> Void
    @State private var review: Review?

    private var reserved: String {
        guard !hidden else { return "••••••" }
        guard let total = try? snapshot.wishes.reduce(0, { try sumFen($0, $1.reservedFen) }) else {
            return "金额待核对"
        }
        return Yuan.format(total)
    }

    var body: some View {
        let active = snapshot.wishes.filter { $0.status.isOpen }
        let saving = active.filter { $0.status == .saving }
        let paused = active.filter { $0.status == .paused }
        let watching = active.filter { $0.status == .watching }
        let achieved = snapshot.wishes.filter { $0.status == .achieved }
        let proposal = snapshot.wishAllocation()

        VStack(alignment: .leading, spacing: FolioLayout.sectionGap) {
            FolioPlanSummary(title: "心愿预留", amount: reserved, amountID: "wishes.saved") {
                if snapshot.wishes.isEmpty {
                    Text("先收藏，再决定什么时候买。")
                        .font(FolioFont.detail)
                        .foregroundStyle(FolioTheme.secondaryText)
                } else {
                    let states = [(saving.count, "攒钱中"), (paused.count, "已暂停"),
                                  (watching.count, "已收藏"), (achieved.count, "已实现")]
                    let summary = states.filter { $0.0 > 0 }.map { "\($0.0) 个\($0.1)" }.joined(separator: " · ")
                    Text(summary.isEmpty ? "暂无进行中的心愿" : summary)
                        .font(FolioFont.detail)
                        .foregroundStyle(FolioTheme.secondaryText)
                    if !hidden, let proposal {
                        FolioDivider(inset: 0)
                        allocation(proposal)
                    }
                }
            }

            if snapshot.wishes.isEmpty {
                FolioCard(padding: FolioLayout.widePageInset) {
                    VStack(spacing: FolioLayout.rowGap) {
                        FolioIconBadge(symbol: "heart", color: FolioTheme.accent, size: 52)
                        Text("还没有心愿").font(FolioFont.section)
                        Text("收藏想买的东西或一次旅行，慢慢留出预算。")
                            .font(FolioFont.detail)
                            .foregroundStyle(FolioTheme.secondaryText)
                            .multilineTextAlignment(.center)
                        Button {
                            creating = true
                        } label: {
                            Label("添加第一个心愿", systemImage: "plus")
                        }
                        .buttonStyle(FolioPrimaryActionStyle())
                        .padding(.top, 4)
                        .accessibilityIdentifier("wishes.first")
                    }
                    .frame(maxWidth: .infinity)
                }
            } else {
                group("攒钱中", saving)
                if !hidden && !saving.isEmpty && proposal == nil {
                    guidance
                }
                group("已暂停", paused)
                group("收藏清单", watching)
                group("已实现", achieved)
                group("已放弃", snapshot.wishes.filter { $0.status == .cancelled })
            }
        }
        .sheet(item: $review) { review in
            AmountVisibilityGate { WishAllocationEditor(snapshot: review.snapshot, proposal: review.proposal) }
        }
    }

    private func allocation(_ proposal: WishAllocation) -> some View {
        let tint = proposal.releasing ? FolioTheme.warning : FolioTheme.accent
        return Button {
            review = Review(snapshot: snapshot, proposal: proposal)
        } label: {
            FolioLedgerLine(
                symbol: proposal.releasing ? "arrow.uturn.backward.circle" : "sparkles",
                tint: tint, disclosure: true
            ) {
                Text(proposal.releasing ? "建议释放预留" : "可以再攒")
                    .font(FolioFont.headline)
                Text(proposal.releasing ? "缓解本期缺口" : "按优先级分配给 \(proposal.lines.count) 个心愿")
                    .font(FolioFont.detail)
                    .foregroundStyle(FolioTheme.secondaryText)
            } value: {
                FolioLedgerAmount(Yuan.format(proposal.totalFen))
                    .font(FolioFont.amount)
                    .foregroundStyle(tint)
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("wishes.allocation")
    }

    @ViewBuilder
    private var guidance: some View {
        if snapshot.plan.projection == nil {
            Text(snapshot.plan.issue?.errorDescription ?? "添加现金账户后可以开始预留。")
                .font(FolioFont.detail)
                .foregroundStyle(FolioTheme.secondaryText)
        } else if !snapshot.imports.pending.isEmpty || !snapshot.plan.gaps.isEmpty {
            Label("有待确认账单或账户余额不足，暂不建议增加预留。", systemImage: "exclamationmark.circle")
                .font(FolioFont.detail)
                .foregroundStyle(FolioTheme.warning)
        } else if snapshot.plan.livingCostFen == nil {
            Button(action: onOpenSettings) {
                FolioCard(padding: 0) {
                    FolioLedgerLine(symbol: "slider.horizontal.3", tint: FolioTheme.accent, disclosure: true) {
                        Text("设置基本生活费").font(FolioFont.headline)
                        Text("留足日常开销后，再为心愿分配余钱。")
                            .font(FolioFont.detail)
                            .foregroundStyle(FolioTheme.secondaryText)
                    } value: { EmptyView() }
                    .padding(.horizontal, FolioLayout.cardInset)
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("wishes.settings")
        }
    }

    @ViewBuilder
    private func group(_ title: String, _ wishes: [Wish]) -> some View {
        if !wishes.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                FolioSectionHeader(title, subtitle: "\(wishes.count) 项")
                    .padding(.horizontal, 4)
                FolioCard(padding: 0) {
                    VStack(spacing: 0) {
                        ForEach(wishes) { wish in
                            if wish.id != wishes.first?.id { FolioDivider() }
                            NavigationLink(value: LedgerDestination.wish(wish.id)) {
                                WishRow(wish: wish, hidden: hidden)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("wish.row.\(wish.draft.name)")
                        }
                    }
                    .padding(.horizontal, FolioLayout.cardInset)
                }
            }
        }
    }
}

private struct WishRow: View {
    let wish: Wish
    let hidden: Bool

    private var saving: Bool { wish.status == .saving || wish.status == .paused }

    private var symbol: String {
        switch wish.status {
        case .watching: "heart"
        case .saving: "heart.fill"
        case .paused: "pause.circle"
        case .achieved: "checkmark.circle.fill"
        case .cancelled: "xmark.circle"
        }
    }

    private var tint: Color {
        switch wish.status {
        case .achieved: FolioTheme.positive
        case .cancelled, .paused: FolioTheme.secondaryText
        case .watching, .saving: FolioTheme.accent
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            FolioLedgerLine(symbol: symbol, tint: tint, disclosure: true) {
                Text(wish.draft.name).font(FolioFont.headline).lineLimit(2)
                if saving && !hidden {
                    Text("目标 \(Yuan.format(wish.draft.targetFen))")
                        .font(FolioFont.caption).monospacedDigit()
                        .foregroundStyle(FolioTheme.secondaryText).privacySensitive()
                }
                if wish.status.isOpen { metadata }
            } value: {
                if saving {
                    FolioLedgerAmount(hidden ? "••••" : Yuan.format(wish.reservedFen))
                        .font(FolioFont.amount)
                        .foregroundStyle(hidden ? FolioTheme.secondaryText : FolioTheme.text)
                        .accessibilityLabel(hidden ? "金额已隐藏" : "已存 \(Yuan.format(wish.reservedFen))")
                    if !hidden {
                        FolioLedgerAmount(wish.gapLabel)
                            .font(FolioFont.caption).foregroundStyle(FolioTheme.secondaryText)
                    }
                } else if wish.status.isOpen {
                    FolioLedgerAmount(hidden ? "••••" : Yuan.format(wish.draft.targetFen))
                        .font(FolioFont.amount)
                        .accessibilityLabel(hidden ? "目标金额已隐藏" : "目标 \(Yuan.format(wish.draft.targetFen))")
                } else {
                    Text(wish.label(hidden: hidden)).font(FolioFont.detail).foregroundStyle(tint)
                }
            }
            if saving && !hidden {
                FolioProgressBar(fraction: wish.progressFraction, tint: wish.progressTint, height: 6)
                    .padding(.leading, 50)
                    .padding(.bottom, FolioLayout.rowGap)
            }
        }
        .contentShape(Rectangle())
    }

    private var metadata: some View {
        VStack(alignment: .leading, spacing: 4) {
            let priority = wish.draft.priority == .high ? "优先" : "\(wish.draft.priority.title)优先级"
            let status = wish.status == .paused ? "已暂停 · " : ""
            Text(status + priority + (wish.draft.targetDay.map { " · \($0)" } ?? ""))
            if let end = wish.draft.coolingUntil {
                TimelineView(.explicit([Date(), end].sorted())) { context in
                    if wish.cooling(at: context.date) {
                        Label("冷静期", systemImage: "hourglass")
                            .foregroundStyle(FolioTheme.warning)
                    }
                }
            }
        }
        .font(FolioFont.caption)
        .foregroundStyle(FolioTheme.secondaryText)
    }
}
