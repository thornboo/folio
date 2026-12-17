import SwiftUI

struct RuleConfirmation: View {
    let plan: RulePreview
    let saving: Bool
    let approve: () -> Void

    private var draft: RuleDraft { plan.draft }

    var body: some View {
        List {
            Section {
                LedgerBanner {
                    Label("只补充空白分类", systemImage: "tag")
                        .font(.subheadline.weight(.medium)).foregroundStyle(FolioTheme.accent)
                    Text(draft.source.merchant).font(.title2.bold())
                    Text(draft.source.details).font(.subheadline).foregroundStyle(.secondary)
                    Label(draft.category.path, systemImage: "arrow.turn.down.right")
                        .font(.headline).accessibilityIdentifier("rule.target")
                }
            }
            Section {
                LabeledContent("单笔上限", value: Yuan.format(draft.singleFen))
                LabeledContent("每月上限", value: Yuan.format(draft.monthlyFen))
                LabeledContent("本月剩余", value: Yuan.format(plan.remainingFen))
                    .accessibilityIdentifier("rule.remaining")
                LabeledContent("有效期", value: "确认起 \(draft.days) 天内")
                LabeledContent("截止", value: RuleTime.display(plan.expires))
            } header: {
                Text("授权范围")
            } footer: {
                if let previous = plan.previous {
                    Text(
                        "确认后将替换第 \(previous.revision) 版「\(previous.category.path)」。本月已用 \(Yuan.format(plan.usedFen))，不会清零。"
                    )
                } else {
                    Text("仅适用于确认后发生、并在授权期内导入的支出。按北京时间每月重算额度。")
                }
            }
            .monospacedDigit()
            .listRowBackground(FolioTheme.card)
            Section {
                if let suggestion = plan.suggestion {
                    Text("作为依据的 \(suggestion.count) 笔已手动分类，试算会跳过这些记录。")
                        .font(.subheadline).foregroundStyle(.secondary)
                        .accessibilityIdentifier("habits.skipExplanation")
                }
                LabeledContent("可归类 \(plan.hits) 笔", value: "跳过 \(plan.samples.count - plan.hits) 笔")
                    .font(.headline).accessibilityIdentifier("rule.samples")
                ForEach(plan.samples.prefix(3)) { item in
                    sample(item)
                }
                if plan.samples.count > 3 {
                    NavigationLink("查看全部 \(plan.samples.count) 笔") {
                        List(plan.samples) { item in sample(item) }
                            .navigationTitle("历史试算")
                    }
                }
            } header: {
                Text("历史试算")
            } footer: {
                Text("假设这些记录按时间顺序占用本月剩余额度。试算不会改动旧账，也不会消耗额度。")
            }
            .listRowBackground(FolioTheme.card)
        }
        .scrollContentBackground(.hidden)
        .folioCanvasBackground()
        .navigationTitle("核对规则")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(saving)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 10) {
                Text("只在本机执行，可随时停用或逐笔撤销分类。")
                    .font(.footnote).foregroundStyle(.secondary)
                Button(action: approve) {
                    Text(saving ? "正在保存" : (plan.previous == nil ? "确认启用" : "确认替换并启用"))
                        .font(.headline).frame(maxWidth: .infinity, minHeight: 34)
                }
                .buttonStyle(.borderedProminent)
                .disabled(saving)
                .accessibilityIdentifier("rule.enable")
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
            .background(.regularMaterial)
        }
    }

    private func sample(_ item: RulePreview.Sample) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(item.entry.businessDay).font(.subheadline)
                Text(item.exclusion ?? "符合条件")
                    .font(.footnote)
                    .foregroundStyle(item.exclusion == nil ? FolioTheme.positive : .secondary)
            }
            Spacer(minLength: 4)
            Text(Yuan.format(item.entry.amountFen)).monospacedDigit()
        }
    }
}
