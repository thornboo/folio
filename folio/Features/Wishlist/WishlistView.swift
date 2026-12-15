import SwiftUI

struct WishlistView: View {
    let snapshot: LedgerSnapshot
    @Binding var hidden: Bool
    @State private var creating = false
    private struct Review: Identifiable {
        let id = UUID()
        let snapshot: LedgerSnapshot
        let proposal: WishAllocation
    }
    @State private var review: Review?
    @State private var settings = false

    var body: some View {
        let active = snapshot.wishes.filter { $0.status.isOpen }
        let closed = snapshot.wishes.filter { !$0.status.isOpen }
        let saving = active.filter { $0.status != .watching }
        let proposal = snapshot.wishAllocation()
        List {
            LedgerBanner {
                Label("心愿预留", systemImage: "heart.fill").font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                if let total = try? snapshot.wishes.reduce(0, { try sumFen($0, $1.reservedFen) }) {
                    WishAmount(amount: total, hidden: hidden).accessibilityIdentifier("wishes.saved")
                } else {
                    Text("金额待核对").font(.title2.bold())
                }
                if snapshot.wishes.isEmpty {
                    Text("先收藏，再决定什么时候买").font(.subheadline).foregroundStyle(.secondary)
                } else {
                    Text("\(active.count) 个进行中 · \(closed.count { $0.status == .achieved }) 个已实现")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
            if hidden {
                Text("显示金额后可添加心愿和调整预留。").font(.footnote).foregroundStyle(.secondary)
            } else if let proposal {
                Section {
                    Button {
                        review = Review(snapshot: snapshot, proposal: proposal)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: proposal.releasing ? "arrow.uturn.backward.circle.fill" : "sparkles")
                                .font(.title2).foregroundStyle(proposal.releasing ? Color.planWarning : Color.blue)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(
                                    proposal.releasing
                                        ? "建议释放 \(Yuan.format(proposal.totalFen))"
                                        : "可以再攒 \(Yuan.format(proposal.totalFen))"
                                ).font(.headline)
                                Text(proposal.releasing ? "查看对本期缺口的影响" : "查看 \(proposal.lines.count) 个心愿的分配建议")
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
                        }.padding(.vertical, 5).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityIdentifier("wishes.allocation")
                }
            }
            if snapshot.wishes.isEmpty {
                Section {
                    Button {
                        creating = true
                    } label: {
                        Label("添加第一个心愿", systemImage: "plus.circle.fill").fontWeight(.medium)
                            .frame(maxWidth: .infinity, minHeight: 42)
                    }.disabled(hidden).accessibilityIdentifier("wishes.first")
                } footer: {
                    Text("收藏一件想买的东西或一次旅行。开始攒钱后，你可以为它留出一部分可支配金额。")
                }
            } else {
                group("攒钱计划", saving)
                group("收藏", active.filter { $0.status == .watching })
                if !hidden && !saving.isEmpty && proposal == nil {
                    guidance
                }
                group("已实现", closed.filter { $0.status == .achieved })
                group("已放弃", closed.filter { $0.status == .cancelled })
            }
        }
        .navigationTitle("心愿单")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            CreditVisibilityButton(hidden: $hidden)
            Button("添加心愿", systemImage: "plus") { creating = true }
                .accessibilityIdentifier("wishes.add").disabled(hidden)
        }
        .sheet(isPresented: $creating) { WishEditor() }
        .sheet(item: $review) { review in
            WishAllocationEditor(snapshot: review.snapshot, proposal: review.proposal)
        }
        .sheet(isPresented: $settings) { PlanningEditor(plan: snapshot.plan) }
    }

    @ViewBuilder private var guidance: some View {
        if snapshot.plan.projection == nil {
            Text(snapshot.plan.issue?.errorDescription ?? "添加现金账户后可以开始预留。")
                .font(.footnote).foregroundStyle(.secondary)
        } else if !snapshot.imports.pending.isEmpty || !snapshot.plan.gaps.isEmpty {
            Text("有待确认的账单或扣款账户余额不足，暂不建议增加预留。")
                .font(.footnote).foregroundStyle(Color.planWarning)
        } else if snapshot.plan.livingCostFen == nil {
            Section {
                Button("设置基本生活费") { settings = true }.accessibilityIdentifier("wishes.settings")
            } footer: {
                Text("设置后，folio 会先留出生活费，再建议如何分配剩余的钱。")
            }
        }
    }

    @ViewBuilder private func group(_ title: String, _ wishes: [Wish]) -> some View {
        if !wishes.isEmpty {
            Section(title) {
                ForEach(wishes) { wish in
                    NavigationLink(value: LedgerDestination.wish(wish.id)) {
                        WishRow(wish: wish, hidden: hidden)
                    }.accessibilityIdentifier("wish.row.\(wish.draft.name)")
                }
            }
        }
    }
}

private struct WishRow: View {
    let wish: Wish
    let hidden: Bool
    private var saving: Bool { wish.status == .saving || wish.status == .paused }

    @ViewBuilder private var status: some View {
        if wish.status == .watching {
            Text("优先级 · \(wish.draft.priority.title)")
        } else if saving && !hidden && wish.status != .paused && !wish.funded {
            Text("已攒 \(Yuan.format(wish.reservedFen))")
        } else {
            Text(wish.label(hidden: hidden))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(wish.draft.name).font(.headline).lineLimit(2)
                Spacer(minLength: 6)
                if wish.status == .achieved {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                } else if wish.status.isOpen {
                    Text(hidden ? "••••" : Yuan.format(wish.draft.targetFen)).monospacedDigit().fontWeight(.medium)
                        .lineLimit(1).minimumScaleFactor(0.65).privacySensitive()
                }
            }
            if saving && !hidden {
                ProgressView(value: Double(wish.reservedFen), total: Double(wish.draft.targetFen))
                    .tint(wish.status == .paused ? .secondary : .blue)
                    .accessibilityLabel("攒钱进度")
            }
            HStack(spacing: 6) {
                if wish.status.isOpen, let end = wish.draft.coolingUntil {
                    TimelineView(.explicit([Date(), end].sorted())) { context in
                        if wish.cooling(at: context.date) {
                            Label("冷静期", systemImage: "hourglass")
                        } else {
                            status
                        }
                    }
                } else {
                    status
                }
                if let day = wish.draft.targetDay, wish.status.isOpen { Text("· \(day)") }
                Spacer()
                if wish.draft.priority == .high && wish.status.isOpen {
                    Image(systemName: "flag.fill").foregroundStyle(.orange).accessibilityLabel("高优先级")
                }
            }.font(.subheadline).foregroundStyle(.secondary)
        }.padding(.vertical, 7)
    }
}
