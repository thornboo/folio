import SwiftUI

struct WishDetail: View {
    private enum Editor: String, Identifiable {
        case edit, save, release, purchase
        var id: String { rawValue }
    }

    let wish: Wish
    let snapshot: LedgerSnapshot
    @Binding var hidden: Bool
    let showEntry: (LedgerEntry) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(LedgerSession.self) private var session
    @State private var editor: Editor?
    @State private var cancelling = false
    @State private var unlinking = false
    @State private var issue: String?

    private var purchase: LedgerEntry? { snapshot.entries.first { $0.id == wish.purchaseID } }
    private func shown(_ fen: Int64) -> String { hidden ? "••••" : Yuan.format(fen) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: FolioLayout.sectionGap) {
                summaryBanner

                if wish.status.isOpen {
                    if hidden {
                        Text("显示金额后可调整心愿和预留。")
                            .font(FolioFont.detail)
                            .foregroundStyle(FolioTheme.secondaryText)
                    } else {
                        purchaseOptions
                    }
                } else if let purchase {
                    receiptCard(purchase)
                } else if wish.status == .cancelled {
                    Button {
                        changeStatus(.watching)
                    } label: {
                        Label("重新收藏这个心愿", systemImage: "heart")
                    }
                    .buttonStyle(FolioPrimaryActionStyle(fullWidth: true))
                    .accessibilityIdentifier("wish.reopen")
                }

                detailsCard
                if !wish.changes.isEmpty { history }

                if wish.status.isOpen {
                    Button(role: .destructive) {
                        cancelling = true
                    } label: {
                        Label("放弃这个心愿", systemImage: "trash")
                            .font(FolioFont.headline)
                            .foregroundStyle(FolioTheme.danger)
                            .frame(maxWidth: .infinity, minHeight: FolioLayout.minActionHeight)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("wish.cancel")
                    .disabled(hidden)
                    .confirmationDialog("放弃这个心愿？", isPresented: $cancelling, titleVisibility: .visible) {
                        Button("确认放弃", role: .destructive) { changeStatus(.cancelled) }
                        Button("取消", role: .cancel) {}
                    } message: {
                        Text(
                            wish.reservedFen > 0
                                ? "将释放已攒的 \(shown(wish.reservedFen))，记录会保留，之后可随时重新收藏。"
                                : "记录会保留，之后可随时重新收藏。"
                        )
                    }
                }
            }
            .frame(maxWidth: FolioLayout.maxContentWidth)
            .padding(.horizontal, FolioLayout.pageInset)
            .padding(.top, 10)
            .padding(.bottom, 32)
            .frame(maxWidth: .infinity)
        }
        .folioCanvasBackground()
        .navigationTitle(wish.draft.name)
        .navigationBarTitleDisplayMode(.inline)
        .disabled(session.saving)
        .toolbar {
            CreditVisibilityButton(hidden: $hidden)
            if wish.status.isOpen {
                Button("编辑") { editor = .edit }
                    .accessibilityIdentifier("wish.edit")
                    .disabled(session.saving || hidden)
            }
        }
        .sheet(item: $editor) { selection in
            AmountVisibilityGate {
                switch selection {
                case .edit: WishEditor(wish: wish)
                case .save, .release: WishMoneyEditor(wish: wish, snapshot: snapshot, releasing: selection == .release)
                case .purchase: WishCheckout(wish: wish, snapshot: snapshot)
                }
            }
        }
        .alert("未能更新心愿", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(issue ?? "")
        }
    }

    private var summaryBanner: some View {
        let paid = purchase
        let saving = wish.status == .saving || wish.status == .paused
        let value = paid?.amountFen ?? (saving ? wish.reservedFen : wish.draft.targetFen)
        let title = paid != nil ? "成交金额" : (saving ? "已存金额" : "目标金额")
        return FolioPlanSummary(title: title, amount: hidden ? "••••••" : Yuan.format(value), amountID: "wish.value") {
            if saving && !hidden {
                FolioProgressBar(fraction: wish.progressFraction, tint: wish.progressTint)
                Text("目标 \(Yuan.format(wish.draft.targetFen)) · \(wish.gapLabel)")
                    .font(FolioFont.detail).monospacedDigit()
                    .foregroundStyle(FolioTheme.secondaryText).privacySensitive()
                FolioDivider(inset: 0)
            }
            HStack {
                Label(wish.label(hidden: hidden), systemImage: paid == nil ? "heart" : "checkmark.circle.fill")
                    .font(FolioFont.detail.weight(.medium))
                    .foregroundStyle(paid == nil ? FolioTheme.secondaryText : FolioTheme.positive)
                    .accessibilityIdentifier("wish.status")
                Spacer()
                if let paid {
                    Text(paid.businessDay).font(FolioFont.detail).foregroundStyle(FolioTheme.secondaryText)
                } else if saving && !hidden {
                    let paused = wish.status == .paused
                    Button {
                        changeStatus(paused ? .saving : .paused)
                    } label: {
                        Label(paused ? "继续攒钱" : "暂停攒钱", systemImage: paused ? "play.circle" : "pause.circle")
                            .font(FolioFont.detail.weight(.medium))
                            .frame(minHeight: FolioLayout.minHit)
                    }
                    .accessibilityIdentifier(paused ? "wish.resume" : "wish.pause")
                }
            }
            if wish.status.isOpen && !hidden {
                savingActions
            }
        }
    }

    @ViewBuilder
    private var savingActions: some View {
        if wish.status == .watching {
            Button {
                changeStatus(.saving)
            } label: {
                Label("开始攒钱", systemImage: "plus")
            }
            .buttonStyle(FolioPrimaryActionStyle(fullWidth: true))
            .accessibilityIdentifier("wish.start")
        } else if wish.canReceive || wish.reservedFen > 0 {
            let layout = typeSize >= .xxLarge
                ? AnyLayout(VStackLayout(spacing: FolioLayout.rowGap))
                : AnyLayout(HStackLayout(spacing: FolioLayout.rowGap))
            layout {
                if wish.canReceive {
                    Button {
                        editor = .save
                    } label: {
                        Label("预留一笔", systemImage: "plus")
                    }
                    .buttonStyle(FolioPrimaryActionStyle(fullWidth: true))
                    .accessibilityIdentifier("wish.save")
                }
                if wish.reservedFen > 0 {
                    Button {
                        editor = .release
                    } label: {
                        Label("释放预留", systemImage: "minus")
                            .font(FolioFont.headline)
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity, minHeight: FolioLayout.minActionHeight)
                            .foregroundStyle(FolioTheme.onAccentSoft)
                            .background(FolioTheme.accentSoft, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("wish.release")
                }
            }
        }
    }

    private var purchaseOptions: some View {
        FolioCard(padding: 0) {
            VStack(spacing: 0) {
                NavigationLink(value: LedgerDestination.wishImpact(wish.id)) {
                    FolioLedgerLine(symbol: "chart.bar", tint: FolioTheme.accent, disclosure: true) {
                        Text("试算购买影响").font(FolioFont.headline)
                        Text("查看买后日均可用金额，不会记账。")
                            .font(FolioFont.detail).foregroundStyle(FolioTheme.secondaryText)
                    } value: { EmptyView() }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("wish.impact")

                FolioDivider()
                if let end = wish.draft.coolingUntil {
                    TimelineView(.explicit([Date(), end].sorted())) { context in
                        if wish.cooling(at: context.date) {
                            FolioLedgerLine(symbol: "hourglass", tint: FolioTheme.warning) {
                                Text("冷静期中").font(FolioFont.headline)
                                Text("冷静至 \(end.ledgerTime)，可在编辑中调整。")
                                    .font(FolioFont.detail).foregroundStyle(FolioTheme.secondaryText)
                            } value: { EmptyView() }
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("wish.waiting")
                        } else {
                            checkoutButton
                        }
                    }
                } else {
                    checkoutButton
                }
            }
            .padding(.horizontal, FolioLayout.cardInset)
            .padding(.vertical, 4)
        }
    }

    private var checkoutButton: some View {
        Button {
            editor = .purchase
        } label: {
            FolioLedgerLine(symbol: "bag", tint: FolioTheme.accent, disclosure: true) {
                Text("登记购买").font(FolioFont.headline)
                Text(snapshot.isEmpty ? "添加账户后可以登记购买。" : "新记一笔，或关联已有支出。")
                    .font(FolioFont.detail).foregroundStyle(FolioTheme.secondaryText)
            } value: { EmptyView() }
        }
        .buttonStyle(.plain)
        .disabled(snapshot.isEmpty)
        .accessibilityIdentifier("wish.purchase")
    }

    private var detailsCard: some View {
        VStack(alignment: .leading, spacing: FolioLayout.rowGap) {
            FolioSectionHeader("心愿信息")
            FolioCard {
                VStack(alignment: .leading, spacing: FolioLayout.rowGap) {
                    LabeledContent("优先级", value: wish.draft.priority.title)
                    if let day = wish.draft.targetDay {
                        FolioDivider(inset: 0)
                        LabeledContent("目标日期", value: day)
                    }
                    if let address = wish.draft.productURL, let url = WishDraft.webAddress(address) {
                        FolioDivider(inset: 0)
                        Link(destination: url) {
                            Label(url.host ?? "查看商品", systemImage: "arrow.up.right.square")
                                .frame(minHeight: FolioLayout.minHit)
                        }
                    }
                    if let note = wish.draft.note {
                        FolioDivider(inset: 0)
                        Text(note)
                            .font(FolioFont.detail)
                            .foregroundStyle(FolioTheme.secondaryText)
                            .textSelection(.enabled)
                    }
                }
            }
        }
    }

    private var history: some View {
        VStack(alignment: .leading, spacing: FolioLayout.rowGap) {
            FolioSectionHeader("攒钱记录", subtitle: "\(wish.changes.count) 条")
            FolioCard(padding: 0) {
                VStack(spacing: 0) {
                    ForEach(wish.changes) { change in
                        if change.id != wish.changes.first?.id { FolioDivider() }
                        let added = change.amountFen > 0
                        FolioLedgerLine(
                            symbol: added ? "plus" : "minus",
                            tint: added ? FolioTheme.accent : FolioTheme.secondaryText
                        ) {
                            Text(change.purchaseID == nil
                                ? (added ? "存入预留" : "释放预留")
                                : (added ? "恢复预留" : "购买时结清预留"))
                                .font(FolioFont.headline)
                            Text(change.date, format: .dateTime.year().month().day().hour().minute())
                                .font(FolioFont.caption)
                                .foregroundStyle(FolioTheme.secondaryText)
                        } value: {
                            FolioLedgerAmount((added && !hidden ? "+" : "") + shown(change.amountFen))
                                .font(FolioFont.amount)
                        }
                    }
                }
                .padding(.horizontal, FolioLayout.cardInset)
                .padding(.vertical, 4)
            }
        }
    }

    private func receiptCard(_ entry: LedgerEntry) -> some View {
        FolioCard {
            VStack(alignment: .leading, spacing: FolioLayout.rowGap) {
                Button {
                    showEntry(entry)
                } label: {
                    FolioLedgerLine(symbol: "receipt", tint: FolioTheme.accent, disclosure: true) {
                        Text("查看购买账单").font(FolioFont.headline)
                        Text(entry.accountName).font(FolioFont.detail).foregroundStyle(FolioTheme.secondaryText)
                    } value: { EmptyView() }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("wish.receipt")

                FolioDivider(inset: 0)
                LabeledContent("原目标金额", value: shown(wish.draft.targetFen)).monospacedDigit()
                if wish.releasedFen > 0 {
                    LabeledContent("购买前心愿预留", value: shown(wish.releasedFen)).monospacedDigit()
                    if wish.convertedFen > 0 {
                        LabeledContent("其中转为还款预留", value: shown(wish.convertedFen)).monospacedDigit()
                    }
                    if !hidden && wish.releasedFen > entry.amountFen {
                        LabeledContent("释放剩余预留", value: shown(wish.releasedFen - entry.amountFen))
                            .monospacedDigit().privacySensitive()
                    }
                }
                if entry.refundedFen > 0 {
                    LabeledContent("已退款", value: shown(entry.refundedFen)).monospacedDigit()
                    LabeledContent("实际支出", value: shown(entry.amountFen - entry.refundedFen)).monospacedDigit()
                }

                FolioDivider(inset: 0)
                Button("解除与账单的关联") { unlinking = true }
                    .font(FolioFont.headline)
                    .frame(maxWidth: .infinity, minHeight: FolioLayout.minHit)
                    .foregroundStyle(FolioTheme.accent)
                    .disabled(hidden)
                    .accessibilityIdentifier("wish.unlink")
                    .confirmationDialog("解除与购买账单的关联？", isPresented: $unlinking, titleVisibility: .visible) {
                        Button("确认解除") { update { try await $0.unlinkWish(wish) } }
                        Button("取消", role: .cancel) {}
                    } message: {
                        Text(
                            wish.releasedFen > 0
                                ? "保留原支出和账户余额，恢复心愿及 \(shown(wish.releasedFen)) 预留。"
                                : "保留原支出和账户余额，恢复购买前的心愿状态。"
                        )
                    }
            }
        }
    }

    private func changeStatus(_ status: WishStatus) {
        update { try await $0.setWish(wish, status: status) }
    }

    private func update(_ action: @escaping @MainActor (LedgerStore) async throws -> Void) {
        Task {
            do { try await session.save(action) } catch { issue = messageForLedgerError(error) }
        }
    }
}
