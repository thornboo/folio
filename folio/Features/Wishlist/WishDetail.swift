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
        List {
            summary
            if wish.status.isOpen {
                if hidden {
                    Text("显示金额后可管理心愿。").font(.footnote).foregroundStyle(.secondary)
                } else {
                    actions
                }
            } else if let purchase {
                receipt(purchase)
            } else if wish.status == .cancelled {
                Button("重新收藏") { changeStatus(.watching) }
                    .disabled(hidden).accessibilityIdentifier("wish.reopen")
            }
            details
            if !wish.changes.isEmpty {
                Section("预留记录") {
                    ForEach(wish.changes) { change in
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(
                                    change.purchaseID == nil
                                        ? (change.amountFen > 0 ? "预留" : "释放")
                                        : (change.amountFen > 0 ? "恢复预留" : "购买时释放"))
                                Text(change.date, format: .dateTime.year().month().day().hour().minute())
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text((change.amountFen > 0 && !hidden ? "+" : "") + shown(change.amountFen))
                                .fontWeight(.medium).monospacedDigit().privacySensitive()
                                .foregroundStyle(change.amountFen > 0 ? Color.blue : Color.primary)
                        }.padding(.vertical, 3)
                    }
                }
            }
            if wish.status.isOpen && !hidden {
                Section {
                    Button("放弃心愿", role: .destructive) { cancelling = true }
                        .accessibilityIdentifier("wish.cancel")
                        .confirmationDialog("放弃这个心愿？", isPresented: $cancelling, titleVisibility: .visible) {
                            Button("确认放弃", role: .destructive) { changeStatus(.cancelled) }
                            Button("取消", role: .cancel) {}
                        } message: {
                            Text(
                                wish.reservedFen > 0
                                    ? "将释放 \(shown(wish.reservedFen)) 预留，保留记录。之后可以重新收藏。"
                                    : "保留历史记录，之后可以重新收藏。")
                        }
                }
            }
        }
        .navigationTitle(wish.draft.name).navigationBarTitleDisplayMode(.inline)
        .disabled(session.saving)
        .toolbar {
            CreditVisibilityButton(hidden: $hidden)
            if wish.status.isOpen {
                Button("编辑") { editor = .edit }.accessibilityIdentifier("wish.edit").disabled(hidden || session.saving)
            }
        }
        .sheet(item: $editor) { selection in
            switch selection {
            case .edit: WishEditor(wish: wish)
            case .save, .release: WishMoneyEditor(wish: wish, snapshot: snapshot, releasing: selection == .release)
            case .purchase: WishCheckout(wish: wish, snapshot: snapshot)
            }
        }
        .alert("未能更新心愿", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(issue ?? "")
        }
    }

    private var summary: some View {
        let paid = purchase
        let saving = wish.status == .saving || wish.status == .paused
        return LedgerBanner {
            Label(wish.label(hidden: hidden), systemImage: paid == nil ? "heart.fill" : "checkmark.circle.fill")
                .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                .accessibilityIdentifier("wish.status")
            WishAmount(amount: paid?.amountFen ?? (saving ? wish.reservedFen : wish.draft.targetFen), hidden: hidden)
                .accessibilityIdentifier("wish.value")
            if saving && !hidden {
                ProgressView(value: Double(wish.reservedFen), total: Double(wish.draft.targetFen))
                    .tint(.blue).accessibilityLabel("攒钱进度")
                    .padding(.trailing, 18)
                Text(wish.funded ? "已达到目标金额" : "还差 \(shown(wish.remainingFen))")
                    .font(.footnote).foregroundStyle(.secondary)
            } else if let paid {
                Text("成交金额  ·  \(paid.businessDay)").font(.footnote).foregroundStyle(.secondary)
            } else {
                Text(saving ? "心愿预留" : "目标金额").font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var actions: some View {
        Section {
            if wish.status == .watching {
                Button {
                    changeStatus(.saving)
                } label: {
                    Label("开始攒钱", systemImage: "plus.circle.fill")
                }.accessibilityIdentifier("wish.start")
            } else {
                if wish.canReceive {
                    Button {
                        editor = .save
                    } label: {
                        Label("预留一笔", systemImage: "plus.circle.fill")
                    }.accessibilityIdentifier("wish.save")
                }
                if wish.reservedFen > 0 {
                    Button {
                        editor = .release
                    } label: {
                        Label("释放预留", systemImage: "minus.circle")
                    }.accessibilityIdentifier("wish.release")
                }
                let paused = wish.status == .paused
                Button {
                    changeStatus(paused ? .saving : .paused)
                } label: {
                    Label(paused ? "继续攒钱" : "暂停攒钱", systemImage: paused ? "play.circle" : "pause.circle")
                }.accessibilityIdentifier(paused ? "wish.resume" : "wish.pause")
            }
        } footer: {
            if wish.status == .paused {
                Text("暂停期间保留已攒金额，新的分配建议会跳过这个心愿。")
            } else if wish.status == .watching {
                Text("开始后可以手动预留，确认前不会动用可支配金额。")
            } else if wish.funded {
                Text("已经攒够目标金额。购买前再核对近期还款和生活费。")
            }
        }
        Section {
            if let end = wish.draft.coolingUntil {
                TimelineView(.explicit([Date(), end].sorted())) { context in
                    if wish.cooling(at: context.date) {
                        Label("冷静至 \(end.ledgerTime)", systemImage: "hourglass")
                            .foregroundStyle(.secondary).accessibilityIdentifier("wish.waiting")
                    } else {
                        checkoutButton
                    }
                }
            } else {
                checkoutButton
            }
        } footer: {
            if snapshot.isEmpty {
                Text("先从首页添加付款账户，即可试算和登记购买。")
            } else if wish.draft.coolingUntil != nil {
                Text("可在编辑中调整冷静期。实际付款后再登记或关联支出。")
            } else {
                Text("可关联已有支出，或在购买后记一笔。仅更新本地账本。")
            }
        }
    }

    private var checkoutButton: some View {
        Button {
            editor = .purchase
        } label: {
            Label("试算与登记购买", systemImage: "bag")
        }.accessibilityIdentifier("wish.purchase").disabled(snapshot.isEmpty)
    }

    private var details: some View {
        Section("心愿信息") {
            if wish.status == .saving || wish.status == .paused {
                LabeledContent("目标金额", value: shown(wish.draft.targetFen))
            }
            LabeledContent("优先级", value: wish.draft.priority.title)
            if let day = wish.draft.targetDay { LabeledContent("目标日期", value: day) }
            if let address = wish.draft.productURL, let url = WishDraft.webAddress(address) {
                Link(destination: url) { Label(url.host ?? "查看商品", systemImage: "arrow.up.right.square") }
            }
            if let note = wish.draft.note { Text(note).textSelection(.enabled) }
        }
    }

    private func receipt(_ entry: LedgerEntry) -> some View {
        Section {
            Button {
                showEntry(entry)
            } label: {
                HStack {
                    Label("查看购买账单", systemImage: "receipt")
                    Spacer()
                    Text(entry.accountName).foregroundStyle(Color.secondary)
                    Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(Color.secondary)
                }
            }.accessibilityIdentifier("wish.receipt")
            LabeledContent("原目标金额", value: shown(wish.draft.targetFen))
            if wish.releasedFen > 0 { LabeledContent("已释放心愿预留", value: shown(wish.releasedFen)) }
            if wish.convertedFen > 0 { LabeledContent("其中转作还款预留", value: shown(wish.convertedFen)) }
            if entry.refundedFen > 0 {
                LabeledContent("已退款", value: shown(entry.refundedFen))
                LabeledContent("实际支出", value: shown(entry.amountFen - entry.refundedFen))
            }
            Button("解除关联") { unlinking = true }.accessibilityIdentifier("wish.unlink")
                .disabled(hidden)
                .confirmationDialog("解除与购买账单的关联？", isPresented: $unlinking, titleVisibility: .visible) {
                    Button("确认解除") { update { try await $0.unlinkWish(wish) } }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text(
                        wish.releasedFen > 0
                            ? "保留原支出和账户余额，恢复原来的心愿及 \(shown(wish.releasedFen)) 预留。"
                            : "保留原支出和账户余额，恢复购买之前的心愿状态。")
                }
        } footer: {
            if entry.refundedFen > 0 {
                Text("已收到退款。如需继续攒钱，可以解除关联，保留原始交易与退款记录。")
            } else {
                Text("解除关联会保留支出。如需同时撤销支出，请打开购买账单。")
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
