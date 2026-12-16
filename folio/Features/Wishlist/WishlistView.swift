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
            .frame(maxWidth: 640)
            .padding(.horizontal, 16)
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

    private let wishAccent = Color(red: 0.92, green: 0.30, blue: 0.50)

    var body: some View {
        let active = snapshot.wishes.filter { $0.status.isOpen }
        let closed = snapshot.wishes.filter { !$0.status.isOpen }
        let saving = active.filter { $0.status != .watching }
        let watching = active.filter { $0.status == .watching }
        let proposal = snapshot.wishAllocation()

        VStack(alignment: .leading, spacing: 18) {
            LedgerBanner {
                Label("心愿预留", systemImage: "heart.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(wishAccent)
                if let total = try? snapshot.wishes.reduce(0, { try sumFen($0, $1.reservedFen) }) {
                    WishAmount(amount: total, hidden: hidden).accessibilityIdentifier("wishes.saved")
                } else {
                    Text("金额待核对").font(.title2.bold())
                }
                if snapshot.wishes.isEmpty {
                    Text("先收藏，再决定什么时候买")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    Text("\(active.count) 个进行中 · \(closed.count { $0.status == .achieved }) 个已实现")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            if !hidden, let proposal {
                Button {
                    review = Review(snapshot: snapshot, proposal: proposal)
                } label: {
                    let tint = proposal.releasing ? FolioTheme.warning : FolioTheme.accent
                    HStack(spacing: 12) {
                        FolioIconBadge(
                            symbol: proposal.releasing ? "arrow.uturn.backward.circle.fill" : "sparkles",
                            color: tint,
                            size: 42
                        )
                        VStack(alignment: .leading, spacing: 3) {
                            Text(
                                proposal.releasing
                                    ? "建议释放 \(Yuan.format(proposal.totalFen))"
                                    : "可以再攒 \(Yuan.format(proposal.totalFen))"
                            )
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.primary)
                            Text(proposal.releasing ? "补齐本期缺口，查看调整明细" : "按优先级为 \(proposal.lines.count) 个心愿分配")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(tint)
                    }
                    .padding(16)
                    .background(tint.opacity(0.09), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .strokeBorder(tint.opacity(0.22), lineWidth: 1)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("wishes.allocation")
            }

            if snapshot.wishes.isEmpty {
                FolioCard(padding: 24) {
                    VStack(spacing: 12) {
                        FolioIconBadge(symbol: "heart.fill", color: wishAccent, size: 52)
                        Text("还没有心愿").font(.headline)
                        Text("收藏一件想买的东西或一次旅行，慢慢留出预算，不冲动消费。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Button {
                            creating = true
                        } label: {
                            Label("添加第一个心愿", systemImage: "plus")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 20)
                                .frame(minHeight: 42)
                                .background(FolioTheme.accent, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 4)
                        .accessibilityIdentifier("wishes.first")
                    }
                    .frame(maxWidth: .infinity)
                }
            } else {
                group("攒钱中", saving)
                group("收藏清单", watching)
                if !hidden && !saving.isEmpty && proposal == nil {
                    guidance
                }
                group("已实现", closed.filter { $0.status == .achieved })
                group("已放弃", closed.filter { $0.status == .cancelled })
            }
        }
        .sheet(item: $review) { review in
            AmountVisibilityGate { WishAllocationEditor(snapshot: review.snapshot, proposal: review.proposal) }
        }
    }

    @ViewBuilder
    private var guidance: some View {
        if snapshot.plan.projection == nil {
            Text(snapshot.plan.issue?.errorDescription ?? "添加现金账户后可以开始预留。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
        } else if !snapshot.imports.pending.isEmpty || !snapshot.plan.gaps.isEmpty {
            Text("当前有待确认账单或账户余额不足，暂不建议增加预留。")
                .font(.footnote)
                .foregroundStyle(FolioTheme.warning)
                .padding(.horizontal, 6)
        } else if snapshot.plan.livingCostFen == nil {
            Button(action: onOpenSettings) {
                FolioCard(padding: 15, cornerRadius: 20) {
                    HStack(spacing: 12) {
                        FolioIconBadge(symbol: "slider.horizontal.3", color: FolioTheme.accent, size: 36)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("设置基本生活费").font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                            Text("先留出日常开销，再自动建议余钱怎么攒给心愿").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption2.bold()).foregroundStyle(.tertiary)
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("wishes.settings")
        }
    }

    @ViewBuilder
    private func group(_ title: String, _ wishes: [Wish]) -> some View {
        if !wishes.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                FolioSectionHeader(title, subtitle: "\(wishes.count) 项")
                VStack(spacing: 10) {
                    ForEach(wishes) { wish in
                        NavigationLink(value: LedgerDestination.wish(wish.id)) {
                            WishRow(wish: wish, hidden: hidden)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("wish.row.\(wish.draft.name)")
                    }
                }
            }
        }
    }
}

private struct WishRow: View {
    let wish: Wish
    let hidden: Bool
    private var saving: Bool { wish.status == .saving || wish.status == .paused }
    private var ratio: Double {
        guard wish.draft.targetFen > 0 else { return 0 }
        return Double(wish.reservedFen) / Double(wish.draft.targetFen)
    }

    @ViewBuilder
    private var statusText: some View {
        if wish.status == .watching {
            Text("优先级 · \(wish.draft.priority.title)")
        } else if saving && !hidden && wish.status != .paused && !wish.funded {
            Text("已攒 \(Yuan.format(wish.reservedFen)) (\(Int(min(ratio, 1) * 100))%)")
        } else {
            Text(wish.label(hidden: hidden))
        }
    }

    var body: some View {
        FolioCard(padding: 16, cornerRadius: 20) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text(wish.draft.name)
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    Spacer(minLength: 8)
                    if wish.status == .achieved {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(FolioTheme.positive)
                    } else if wish.status.isOpen {
                        Text(hidden ? "••••" : Yuan.format(wish.draft.targetFen))
                            .font(.subheadline.weight(.bold))
                            .monospacedDigit()
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.65)
                            .privacySensitive()
                    }
                    Image(systemName: "chevron.right")
                        .font(.caption2.bold())
                        .foregroundStyle(.tertiary)
                }

                if saving && !hidden {
                    FolioProgressBar(
                        fraction: ratio,
                        tint: wish.status == .paused ? .secondary : (wish.funded ? FolioTheme.positive : FolioTheme.accent),
                        height: 8
                    )
                }

                HStack(spacing: 6) {
                    if wish.status.isOpen, let end = wish.draft.coolingUntil {
                        TimelineView(.explicit([Date(), end].sorted())) { context in
                            if wish.cooling(at: context.date) {
                                Label("冷静期", systemImage: "hourglass")
                                    .foregroundStyle(FolioTheme.warning)
                            } else {
                                statusText
                            }
                        }
                    } else {
                        statusText
                    }
                    if let day = wish.draft.targetDay, wish.status.isOpen {
                        Text("· \(day)")
                    }
                    Spacer()
                    if wish.draft.priority == .high && wish.status.isOpen {
                        Label("优先", systemImage: "flag.fill")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(FolioTheme.warning)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(FolioTheme.warning.opacity(0.12), in: Capsule())
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }
}
