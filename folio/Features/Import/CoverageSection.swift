import SwiftUI

struct CoverageSection: View {
    let items: [ReconciliationCoverage]

    var body: some View {
        if !items.isEmpty {
            Section {
                ForEach(items) { item in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(item.source.name).font(.subheadline.weight(.semibold))
                        if !item.hasFiles {
                            Text("尚未看到本期账单，请核对是否有流水。")
                        } else if item.unknownRange {
                            Text("有文件未注明完整导出范围，请对照原账单。")
                        } else if !item.gaps.isEmpty {
                            ForEach(item.gaps, id: \.self) { gap in
                                Text("待补查 · \(gap.label)").foregroundStyle(FolioTheme.accent)
                            }
                        } else if let period = item.period {
                            Text("文件覆盖 · \(period.label)")
                        }
                        if item.needsReview {
                            Text("有待确认或未读出的明细").foregroundStyle(.orange)
                        }
                    }
                    .font(.footnote).foregroundStyle(.secondary).monospacedDigit()
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("reconciliation.coverage.\(item.source.rawValue)")
                }
            } header: {
                Text("检查漏记")
            } footer: {
                Text("按文件标明的导出范围核对。待补查的日期可能没有消费，核实后可手动标记完成。")
            }
        }
    }
}
