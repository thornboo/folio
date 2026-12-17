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
    @Environment(LedgerSession.self) private var session
    @State private var editor: Editor?
    @State private var cancelling = false
    @State private var unlinking = false
    @State private var issue: String?

    private var purchase: LedgerEntry? { snapshot.entries.first { $0.id == wish.purchaseID } }
    private func shown(_ fen: Int64) -> String { hidden ? "••••" : Yuan.format(fen) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                summaryBanner

                if wish.status.isOpen {
                    if hidden {
                        Text("显示金额后可调整心愿和预留。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        actionsSection
                        NavigationLink(value: LedgerDestination.wishImpact(wish.id)) {
                            Label("查看购买对资金的影响", systemImage: "chart.line.downtrend.xyaxis")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .accessibilityIdentifier("wish.impact")
                    }
                } else if let purchase {
                    receiptCard(purchase)
                } else if wish.status == .cancelled {
                    Button {
                        changeStatus(.watching)
                    } label: {
                        Label("重新收藏这个心愿", systemImage: "heart")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity, minHeight: 46)
                            .background(
                                FolioTheme.accent,
                                in: RoundedRectangle(cornerRadius: FolioRadius.control, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("wish.reopen")
                }

                detailsCard

                if !wish.changes.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        FolioSectionHeader("攒钱记录", subtitle: "\(wish.changes.count) 条")
                        FolioCard(padding: 6) {
                            VStack(spacing: 0) {
                                ForEach(Array(wish.changes.enumerated()), id: \.element.id) { index, change in
                                    HStack {
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(
                                                change.purchaseID == nil
                                                    ? (change.amountFen > 0 ? "存入预留" : "释放预留")
                                                    : (change.amountFen > 0 ? "恢复预留" : "购买时使用")
                                            )
                                            .font(.subheadline.weight(.medium))
                                            Text(change.date, format: .dateTime.year().month().day().hour().minute())
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Text((change.amountFen > 0 && !hidden ? "+" : "") + shown(change.amountFen))
                                            .font(.subheadline.weight(.bold))
                                            .monospacedDigit()
                                            .foregroundStyle(change.amountFen > 0 ? FolioTheme.accent : .primary)
                                            .privacySensitive()
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 11)

                                    if index < wish.changes.count - 1 {
                                        FolioDivider(inset: 12)
                                    }
                                }
                            }
                        }
                    }
                }

                if wish.status.isOpen {
                    Button(role: .destructive) {
                        cancelling = true
                    } label: {
                        Label("放弃这个心愿", systemImage: "trash")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(FolioTheme.danger)
                            .frame(maxWidth: .infinity, minHeight: 46)
                            .background(
                                FolioTheme.danger.opacity(0.10),
                                in: RoundedRectangle(cornerRadius: FolioRadius.control, style: .continuous))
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
            .frame(maxWidth: 640)
            .padding(.horizontal, 16)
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
        let ratio = wish.draft.targetFen > 0 ? Double(wish.reservedFen) / Double(wish.draft.targetFen) : 0
        return LedgerBanner {
            Label(wish.label(hidden: hidden), systemImage: paid == nil ? "heart.fill" : "checkmark.circle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(paid == nil ? Color(red: 0.92, green: 0.30, blue: 0.50) : FolioTheme.positive)
                .accessibilityIdentifier("wish.status")
            WishAmount(amount: paid?.amountFen ?? (saving ? wish.reservedFen : wish.draft.targetFen), hidden: hidden)
                .accessibilityIdentifier("wish.value")
            if saving && !hidden {
                FolioProgressBar(
                    fraction: ratio,
                    tint: wish.funded ? FolioTheme.positive : FolioTheme.accent,
                    height: 8
                )
                .padding(.trailing, 14)
                Text(wish.funded ? "已攒够目标金额" : "还差 \(shown(wish.remainingFen))")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            } else if let paid {
                Text("成交金额 · \(paid.businessDay)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text(saving ? "心愿预留" : "目标金额")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var actionsSection: some View {
        VStack(spacing: 12) {
            FolioCard(padding: 16) {
                VStack(spacing: 10) {
                    if wish.status == .watching {
                        Button {
                            changeStatus(.saving)
                        } label: {
                            Label("开始攒钱", systemImage: "plus.circle.fill")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .background(
                                    FolioTheme.accent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("wish.start")
                    } else {
                        HStack(spacing: 10) {
                            if wish.canReceive {
                                Button {
                                    editor = .save
                                } label: {
                                    Label("预留一笔", systemImage: "plus.circle.fill")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.white)
                                        .frame(maxWidth: .infinity, minHeight: 42)
                                        .background(
                                            FolioTheme.accent,
                                            in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("wish.save")
                            }
                            if wish.reservedFen > 0 {
                                Button {
                                    editor = .release
                                } label: {
                                    Label("释放预留", systemImage: "minus.circle")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(FolioTheme.accent)
                                        .frame(maxWidth: .infinity, minHeight: 42)
                                        .background(
                                            FolioTheme.accentSoft,
                                            in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("wish.release")
                            }
                        }

                        let paused = wish.status == .paused
                        Button {
                            changeStatus(paused ? .saving : .paused)
                        } label: {
                            Label(paused ? "继续攒钱" : "暂停攒钱", systemImage: paused ? "play.circle" : "pause.circle")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, minHeight: 38)
                                .background(
                                    FolioTheme.cardSecondary, in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier(paused ? "wish.resume" : "wish.pause")
                    }
                }
            }

            if let end = wish.draft.coolingUntil {
                TimelineView(.explicit([Date(), end].sorted())) { context in
                    if wish.cooling(at: context.date) {
                        FolioCard(padding: 15, cornerRadius: 20) {
                            HStack(spacing: 10) {
                                FolioIconBadge(symbol: "hourglass", color: FolioTheme.warning, size: 36)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("冷静期中").font(.subheadline.weight(.semibold))
                                    Text("冷静至 \(end.ledgerTime)，可在右上角编辑中调整。")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .accessibilityIdentifier("wish.waiting")
                    } else {
                        checkoutButton
                    }
                }
            } else {
                checkoutButton
            }
        }
    }

    private var checkoutButton: some View {
        Button {
            editor = .purchase
        } label: {
            Label("买前试算 / 登记购买", systemImage: "bag.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(snapshot.isEmpty ? Color.secondary : FolioTheme.positive)
                .frame(maxWidth: .infinity, minHeight: 46)
                .background(
                    RoundedRectangle(cornerRadius: FolioRadius.control, style: .continuous)
                        .fill(snapshot.isEmpty ? FolioTheme.cardSecondary : FolioTheme.positive.opacity(0.12))
                )
        }
        .buttonStyle(.plain)
        .disabled(snapshot.isEmpty)
        .accessibilityIdentifier("wish.purchase")
    }

    private var detailsCard: some View {
        FolioCard(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                Text("心愿信息").font(.subheadline.weight(.bold))
                if wish.status == .saving || wish.status == .paused {
                    LabeledContent("目标金额", value: shown(wish.draft.targetFen)).font(.subheadline)
                    FolioDivider(inset: 0)
                }
                LabeledContent("优先级", value: wish.draft.priority.title).font(.subheadline)
                if let day = wish.draft.targetDay {
                    FolioDivider(inset: 0)
                    LabeledContent("目标日期", value: day).font(.subheadline)
                }
                if let address = wish.draft.productURL, let url = WishDraft.webAddress(address) {
                    FolioDivider(inset: 0)
                    Link(destination: url) {
                        Label(url.host ?? "查看商品", systemImage: "arrow.up.right.square")
                            .font(.subheadline.weight(.medium))
                    }
                }
                if let note = wish.draft.note {
                    FolioDivider(inset: 0)
                    Text(note)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
        }
    }

    private func receiptCard(_ entry: LedgerEntry) -> some View {
        FolioCard(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                Button {
                    showEntry(entry)
                } label: {
                    HStack(spacing: 10) {
                        FolioIconBadge(symbol: "receipt", color: FolioTheme.positive, size: 36)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("查看购买账单").font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                            Text(entry.accountName).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption2.bold()).foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("wish.receipt")

                FolioDivider(inset: 0)
                LabeledContent("原目标金额", value: shown(wish.draft.targetFen)).font(.subheadline)
                if wish.releasedFen > 0 {
                    LabeledContent("已使用心愿预留", value: shown(wish.releasedFen)).font(.subheadline)
                }
                if wish.convertedFen > 0 {
                    LabeledContent("已留作还款", value: shown(wish.convertedFen)).font(.subheadline)
                }
                if entry.refundedFen > 0 {
                    LabeledContent("已退款", value: shown(entry.refundedFen)).font(.subheadline)
                    LabeledContent("实际支出", value: shown(entry.amountFen - entry.refundedFen)).font(.subheadline)
                }

                FolioDivider(inset: 0)
                Button("解除与账单的关联") { unlinking = true }
                    .font(.subheadline.weight(.semibold))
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
