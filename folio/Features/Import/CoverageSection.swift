import SwiftUI

struct ReconciliationEntry: View {
    let status: ReconciliationStatus?
    let open: () -> Void

    var body: some View {
        FolioCard(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                Button(action: open) {
                    HStack(spacing: 12) {
                        FolioIconBadge(symbol: "arrow.triangle.2.circlepath", color: FolioTheme.accent)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("批量对账").font(.headline).foregroundStyle(.primary)
                            if let due = status?.due {
                                Text("\(due.period.label) · \(due.sources.count) 个来源待核对")
                                    .font(.caption).foregroundStyle(FolioTheme.accent)
                            } else {
                                Text("ZIP 解压、多份账单查重与补漏").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("imports.reconcile")
                if let status, !status.channels.isEmpty {
                    FolioDivider(inset: 0)
                    DisclosureGroup("各平台核对进度") {
                        VStack(alignment: .leading, spacing: 14) {
                            ForEach(status.channels) { channel in
                                HStack(alignment: .firstTextBaseline) {
                                    Text(channel.source.name).fontWeight(.medium)
                                    Spacer()
                                    VStack(alignment: .trailing, spacing: 3) {
                                        if channel.tracked {
                                            Text(channel.verifiedThrough.map { "已核对至 \($0)" } ?? "尚未确认完整周期")
                                            if let period = channel.outstanding {
                                                Text("待核对 · \(period.label)").font(.caption)
                                                    .foregroundStyle(FolioTheme.accent)
                                            }
                                        }
                                        if channel.pending > 0 {
                                            Text("\(channel.pending) 笔待确认").font(.caption).foregroundStyle(.orange)
                                        }
                                    }.multilineTextAlignment(.trailing)
                                }.monospacedDigit().accessibilityElement(children: .combine)
                                    .accessibilityIdentifier("imports.progress.\(channel.source.rawValue)")
                            }
                            Text("核对日期以你确认的连续完整周期为准。待处理账单在核实前不会额外扣减可支配金额。")
                                .font(.caption).foregroundStyle(.secondary)
                        }.padding(.top, 10)
                    }.font(.subheadline)
                }
            }
        }.privacySensitive()
    }
}

struct CoverageSection: View {
    let items: [ReconciliationCoverage]
    let target: ReconciliationPeriod?

    var body: some View {
        if !items.isEmpty {
            Section {
                ForEach(items.filter { $0.hasFiles && !$0.unknownRange }) { item in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(item.source.name).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                        if !item.gaps.isEmpty {
                            ForEach(item.gaps, id: \.self) { gap in
                                Text("待补查 · \(gap.label)").foregroundStyle(FolioTheme.accent)
                            }
                        } else if let period = item.period {
                            Text("文件覆盖 · \(period.label)")
                        }
                    }
                    .font(.footnote).foregroundStyle(.secondary).monospacedDigit()
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("reconciliation.coverage.\(item.source.rawValue)")
                }
                notice(items.filter(\.unknownRange), "无法确定完整导出范围，请对照原账单。")
                notice(items.filter { !$0.hasFiles }, "尚未看到本期账单，请核对是否有流水。")
                notice(items.filter(\.needsReview), "有待确认或未读出的明细。")
            } header: {
                Text(target.map { "检查漏记 · \($0.label)" } ?? "检查漏记")
            } footer: {
                Text("按文件标明的导出范围核对，待补查的日期也可能没有消费。")
            }
        }
    }

    @ViewBuilder private func notice(_ group: [ReconciliationCoverage], _ message: String) -> some View {
        if !group.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                Text(group.map(\.source.name).joined(separator: "、")).font(.subheadline.weight(.semibold))
                Text(message).font(.footnote).foregroundStyle(.secondary)
            }.accessibilityElement(children: .combine)
        }
    }
}
