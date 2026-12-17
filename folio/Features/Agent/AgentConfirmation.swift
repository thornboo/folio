import SwiftUI

extension AgentEffect {
    func activity(_ count: Int) -> String {
        switch self {
        case .classify: "分类 \(count) 笔支出"
        case .link: "关联重复流水"
        case .refund: "确认退款"
        }
    }

    var reverseTitle: String {
        switch self {
        case .classify: "撤销分类"
        case .link: "解除关联"
        case .refund: "撤销退款"
        }
    }
}

extension AgentPlan {
    var completion: String {
        switch (kind, isUndo) {
        case (.classify, false): "已确认 \(changes.count) 笔分类"
        case (.link, false): "已关联流水，余额不变"
        case (.refund, false): "已记录退款 \(Yuan.format(changes[0].amountFen))"
        case (.classify, true): "已撤销 \(changes.count) 笔分类"
        case (.link, true): "已解除关联，来源回到待核对"
        case (.refund, true): "已冲销退款，来源回到待核对"
        }
    }

    var buttonTitle: String {
        switch (kind, isUndo) {
        case (.classify, false): "确认 \(changes.count) 笔分类"
        case (.link, false): "确认是同一笔消费"
        case (.refund, false): "记录退款 \(Yuan.format(changes[0].amountFen))"
        case (.classify, true): "确认撤销 \(changes.count) 笔分类"
        case (.link, true): "确认解除关联"
        case (.refund, true): "确认冲销 \(Yuan.format(changes[0].amountFen))"
        }
    }
}

struct AgentActionButton: View {
    let title: String
    let id: String
    var destructive = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title).font(.headline).multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: 36)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .tint(destructive ? FolioTheme.danger : FolioTheme.accent)
        .accessibilityIdentifier(id)
        .frame(maxWidth: 640)
        .padding(.horizontal, 16).padding(.vertical, 10).frame(maxWidth: .infinity)
        .background(.regularMaterial)
    }
}

/// Display only immutable, locally resolved differences. Adjustments require
/// returning to the selection screen and generating a new preview.
struct AgentConfirmation: View {
    let plan: AgentPlan
    let demo: Bool
    let busy: Bool
    let manualReview: LedgerSnapshot?
    let cancel: () -> Void
    let confirm: () -> Void
    @State private var verified = false
    @State private var reviewingOriginal = false

    private var needsVerification: Bool { plan.kind == .refund && !plan.isUndo }
    private var title: String { plan.isUndo ? plan.kind.reverseTitle : plan.kind.activity(plan.changes.count) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Label(
                    demo ? "练习账本 · 只修改虚构数据" : "我的账本 · 确认后立即生效",
                    systemImage: demo ? "square.stack.3d.up" : "book.closed"
                )
                .font(.subheadline.weight(.medium)).foregroundStyle(FolioTheme.accent)
                if plan.kind == .classify {
                    ForEach(plan.changes) { change in
                        classification(change)
                    }
                    if plan.changes.first?.reversing?.rule != nil {
                        Text("只撤销这一笔，不停用规则，也不返还已用额度。这笔支出不会再次自动分类。")
                            .font(.footnote.weight(.medium)).foregroundStyle(FolioTheme.warning)
                            .accessibilityIdentifier("actions.ruleUndoNotice")
                    }
                    Text(
                        plan.isUndo
                            ? "恢复原分类和锁定状态，项目、标签和金额保持不变。"
                            : "仅调整以上支出分类，保留项目和标签。手动确认的分类会锁定，可从操作记录撤销。"
                    )
                    .font(.footnote).foregroundStyle(.secondary)
                } else if let change = plan.changes.first, let event = change.event {
                    evidence(change, event)
                }
            }
            .frame(maxWidth: 640).padding(16).frame(maxWidth: .infinity)
        }
        .folioCanvasBackground()
        .navigationTitle(title)
        .navigationBarBackButtonHidden()
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("取消", action: cancel).disabled(busy).accessibilityIdentifier("actions.cancel")
            }
            if manualReview != nil, plan.changes.first?.event != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("手动核对") {
                        verified = false
                        reviewingOriginal = true
                    }
                    .disabled(busy)
                    .accessibilityLabel("手动核对原流水")
                    .accessibilityIdentifier("actions.reviewOriginal")
                }
            }
        }
        .sheet(isPresented: $reviewingOriginal) {
            if let manualReview, let event = plan.changes.first?.event {
                AmountVisibilityGate { ImportReviewView(event: event, snapshot: manualReview) }
            }
        }
        .safeAreaInset(edge: .bottom) {
            AgentActionButton(
                title: busy ? "正在核对…" : plan.buttonTitle, id: "actions.confirm",
                destructive: plan.isUndo, action: confirm
            )
            .disabled(busy || (needsVerification && !verified))
        }
    }

    private func classification(_ item: AgentDifference) -> some View {
        FolioCard(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text(item.entry.title).font(.headline)
                    Spacer(minLength: 4)
                    Text(Yuan.format(item.amountFen)).font(.headline).monospacedDigit()
                        .minimumScaleFactor(0.65).layoutPriority(1)
                }
                Text("\(item.entry.businessDay) · \(item.entry.accountName)").font(.footnote).foregroundStyle(
                    .secondary)
                if let rule = item.reversing?.rule {
                    Text("自动分类 · 规则第 \(rule.revision) 版").font(.footnote).foregroundStyle(.secondary)
                }
                FolioDivider(inset: 0)
                LabeledContent("当前分类", value: item.categoryBefore)
                LabeledContent(plan.isUndo ? "还原为" : "调整为") {
                    Text(item.categoryAfter).fontWeight(.semibold).foregroundStyle(FolioTheme.accent)
                }
            }
            .font(.subheadline)
        }
    }

    @ViewBuilder
    private func evidence(_ item: AgentDifference, _ source: ImportEvidence) -> some View {
        let refund = item.kind == .refund
        let original = item.entry
        LedgerBanner {
            Text(original.title).font(.headline)
            Text(Yuan.format(item.amountFen))
                .font(.system(.largeTitle, design: .rounded, weight: .bold))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
            Text(refund ? (plan.isUndo ? "冲销已入账的退款" : "退回 \(original.accountName)") : "余额和支出保持不变")
                .font(.subheadline).foregroundStyle(.secondary)
        }
        FolioCard(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                let date = original.occurredAt.formatted(
                    Date.FormatStyle(date: .numeric, time: .standard, locale: Locale(identifier: "zh_CN")))
                line("原消费", name: original.channel ?? original.accountName, time: date, amount: original.amountFen)
                FolioDivider(inset: 0)
                line(
                    refund ? "退款流水" : "待关联流水", name: source.source.name, time: source.line.timeLabel,
                    amount: item.amountFen)
                FolioDivider(inset: 0)
                LabeledContent("原付款账户", value: original.accountName).font(.subheadline)
                if refund {
                    let net = original.amountFen - original.refundedFen
                    if original.refundedFen > 0 {
                        LabeledContent("已退金额", value: Yuan.format(original.refundedFen)).font(.subheadline)
                    }
                    LabeledContent(plan.isUndo ? "冲销后净支出" : "确认后净支出") {
                        Text(Yuan.format(net - item.refundDelta)).fontWeight(.semibold)
                            .monospacedDigit().foregroundStyle(FolioTheme.accent).accessibilityIdentifier("actions.net")
                    }
                }
            }
        }
        if needsVerification {
            Toggle(isOn: $verified) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("已核实退款到账").font(.headline)
                    Text("请先核对收款账户。这里只记账，不会向商家发起退款。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .tint(FolioTheme.positive)
            .accessibilityIdentifier("actions.received")
        } else {
            Text(note).font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var note: String {
        if plan.kind == .refund {
            return "将冲销这笔退款，扣回对应的账面余额，原消费保留。退款流水将回到待核对。"
        }
        return plan.isUndo
            ? "只解除这条来源与消费的关联。原消费保留，来源回到待核对。"
            : "两条流水的商户、金额和付款账户一致，时间接近。确认后会保留两个来源，消费只计算一次。"
    }

    private func line(_ title: String, name: String, time: String, amount: Int64) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.subheadline.weight(.semibold))
                Spacer(minLength: 4)
                Text(Yuan.format(amount)).font(.subheadline.weight(.semibold)).monospacedDigit()
            }
            Text("\(name) · \(time)")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}
