import SwiftUI

struct ReceiptConfirmation: View {
    let request: ReceiptRequest
    let accounts: [ImportAccount]
    @Binding var inspecting: ReceiptImage?

    var body: some View {
        Section {
            if let remote = request.remote {
                ModelDestinationLabel(profile: remote.profile)
                LabeledContent("最多调用", value: "\(remote.images.count) 次")
            } else {
                Label("仅在本机识别", systemImage: "lock.shield")
            }
            if let limits = request.limits {
                LabeledContent(
                    "仅限账户",
                    value: accounts.filter { limits.accounts.contains($0.id) }.map(\.name).joined(separator: "、"))
                LabeledContent("单笔上限", value: Yuan.format(limits.singleFen))
                LabeledContent("合计上限", value: Yuan.format(limits.totalFen))
            }
        } header: {
            Text(request.limits == nil ? "只识别，不入账" : "仅本批 · 核实后自动记入支出")
        } footer: {
            if request.limits != nil {
                Text("folio 会在本机核对实付金额、交易号和付款账户。疑似重复、退款和不符合条件的项目只进待确认。不会发起支付。")
            }
        }.monospacedDigit().listRowBackground(FolioTheme.card)

        Section {
            ForEach(Array(request.images.enumerated()), id: \.element.id) { offset, image in
                Button {
                    inspecting = image
                } label: {
                    HStack(spacing: 14) {
                        if let preview = UIImage(data: image.jpeg) {
                            Image(uiImage: preview).resizable().scaledToFit().frame(width: 66, height: 85)
                                .clipShape(.rect(cornerRadius: 6)).accessibilityHidden(true)
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            Text("第 \(offset + 1) 张").font(.headline)
                            Text(image.redactions == 0 ? "未自动遮挡，请查看" : "已遮挡 \(image.redactions) 处")
                                .font(.caption).foregroundStyle(.secondary)
                            if image.text.isEmpty { Text("仅核对，不自动入账").font(.caption).foregroundStyle(.orange) }
                        }
                        Spacer()
                        Image(systemName: "arrow.up.left.and.arrow.down.right").foregroundStyle(FolioTheme.accent)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("receipts.inspect.\(offset + 1)")
            }
        } header: {
            Text(request.remote == nil ? "本机处理的图片" : "即将发送的图片 · 点开可放大")
        } footer: {
            if request.remote != nil {
                Text("遮挡可能有遗漏。服务商会收到图中可见的商户、金额、时间等信息，并可能按其政策保留。返回可修改遮挡。发送后无法收回，可能产生费用。")
            }
        }
        .listRowBackground(FolioTheme.card)
        if request.remote != nil {
            Section {
                DisclosureGroup("本次识别提示词") {
                    Text(verbatim: ReceiptReading.instruction + "\n" + ReceiptReading.prompt)
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }.listRowBackground(FolioTheme.card)
        }
    }
}

struct ReceiptResults: View {
    let plan: ReceiptPlan?
    let saved: Bool
    let accounts: [ImportAccount]
    let failures: [Int: String]
    let edit: (ReceiptDraft) -> Void

    var body: some View {
        if let plan {
            Section {
                HStack(spacing: 12) {
                    metric(saved ? "已入账" : "可入账", plan.newCount, .primary)
                    metric("待确认", plan.pendingCount, .orange)
                    metric("重复", plan.duplicates, .secondary)
                }
                .padding(.vertical, 6)
                .accessibilityIdentifier("receipts.counts")
                if plan.expenseFen > 0 {
                    LabeledContent("支出", value: Yuan.format(plan.expenseFen))
                        .accessibilityIdentifier("receipts.expense")
                }
                if plan.incomeFen > 0 { LabeledContent("收入", value: Yuan.format(plan.incomeFen)) }
                if plan.matches > 0 { LabeledContent("关联已有", value: "\(plan.matches) 笔") }
            } footer: {
                if saved {
                    Text("待确认和重复项不影响余额。可在「账单导入」核对流水，或按平台撤销这批导入。")
                } else if plan.importCount == 0 && plan.duplicates == plan.batch.rows.count {
                    Text("本批图片对应的流水都已处理，没有重复入账。")
                } else {
                    Text("点开明细可调整。确认后仅入账项计入收支，待确认项留在「账单导入」中核对。")
                }
            }
            .monospacedDigit().listRowBackground(FolioTheme.card)
        }
        if !failures.isEmpty {
            Section("未识别 · 未写入账本") {
                ForEach(failures.keys.sorted(), id: \.self) { key in
                    VStack(alignment: .leading, spacing: 4) {
                        Text("第 \(key) 张").font(.headline)
                        Text(failures[key] ?? "").font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            .listRowBackground(FolioTheme.card)
        }
        if let plan {
            Section("按选择顺序") {
                ForEach(plan.batch.rows) { row in
                    let proposal = plan.items.first { $0.id == row.id }
                    let repeated = plan.repeated.contains(row.id) || proposal?.decision == .duplicate
                    let canEdit = !saved && plan.batch.limits == nil && !repeated
                    Button {
                        edit(row)
                    } label: {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("\(row.id) · \(cleaned(row.reading.merchant) ?? row.reading.source.name)")
                                    .font(.subheadline.weight(.medium)).lineLimit(2)
                                Text(description(row, proposal, in: plan))
                                    .font(.caption).foregroundStyle(.secondary)
                                if let proposal, proposal.needsReview {
                                    Text(proposal.detail).font(.caption).foregroundStyle(.orange)
                                }
                                if let notice = plan.notice(row: row.id) {
                                    Text(notice.exclusion.map { "未套用规则 · " + $0 } ?? "自动分类 · \(notice.category.path)")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer(minLength: 0)
                            VStack(alignment: .trailing, spacing: 5) {
                                Text(Yuan.format(row.reading.amountFen)).monospacedDigit().fontWeight(.semibold)
                                Text(
                                    repeated
                                        ? "重复" : saved && proposal?.decision == .post ? "已入账" : proposal?.label ?? "跳过"
                                )
                                .foregroundStyle(proposal?.tint ?? .secondary).font(.caption.weight(.medium))
                            }
                            if canEdit {
                                Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 5).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .allowsHitTesting(canEdit)
                    .accessibilityIdentifier("receipts.row.\(row.id)")
                }
            }
            .listRowBackground(FolioTheme.card)
        }
    }

    private func description(_ row: ReceiptDraft, _ proposal: ImportProposal?, in plan: ReceiptPlan) -> String {
        var labels = [row.reading.source.name]
        if let id = proposal?.accountID, let account = accounts.first(where: { $0.id == id }) {
            labels.append(account.name)
        }
        labels.append(proposal?.category ?? row.reading.event.name)
        return labels.joined(separator: " · ")
    }

    private func metric(_ title: String, _ number: Int, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(number)").font(.system(.title, design: .rounded).bold()).foregroundStyle(tint)
            Text(title).font(.subheadline).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }
}
