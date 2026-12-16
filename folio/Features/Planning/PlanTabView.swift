import SwiftUI

struct PlanTabView: View {
    let snapshot: LedgerSnapshot
    @Binding var hidden: Bool
    @Binding var segment: PlanSegment
    let present: (LedgerSheet) -> Void
    let push: (LedgerDestination) -> Void

    @State private var creatingWish = false
    @State private var creatingSavings = false

    private var openWishCount: Int {
        snapshot.wishes.count { $0.status.isOpen }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    Picker("规划视图", selection: $segment) {
                        Text("资金计划").tag(PlanSegment.budget)
                        Text("储蓄").tag(PlanSegment.savings)
                        Text(openWishCount > 0 ? "心愿单 (\(openWishCount))" : "心愿单").tag(PlanSegment.wishes)
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("plan.segment")

                    if segment == .budget {
                        Button("设置") { present(.planningSettings) }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(FolioTheme.accent)
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("plan.settings")
                    } else {
                        Button {
                            if segment == .savings {
                                creatingSavings = true
                            } else {
                                creatingWish = true
                            }
                        } label: {
                            Image(systemName: "plus")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(FolioTheme.accent)
                                .frame(width: 34, height: 34)
                                .background(FolioTheme.accentSoft, in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(segment == .savings ? "新建储蓄目标" : "添加心愿")
                        .accessibilityIdentifier(segment == .savings ? "savings.add" : "wishes.add")
                    }
                }

                switch segment {
                case .budget:
                    PlanContent(
                        snapshot: snapshot,
                        hidden: $hidden,
                        present: present,
                        onOpenWishes: nil,
                        showWishesShortcut: false
                    )
                case .savings:
                    SavingsContent(
                        snapshot: snapshot, hidden: $hidden, creating: $creatingSavings,
                        onOpenSettings: { present(.planningSettings) })
                case .wishes:
                    WishlistContent(
                        snapshot: snapshot,
                        hidden: $hidden,
                        creating: $creatingWish,
                        onOpenSettings: { present(.planningSettings) }
                    )
                }
            }
            .frame(maxWidth: 640)
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 28)
            .frame(maxWidth: .infinity)
        }
        .folioCanvasBackground()
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $creatingWish) {
            WishEditor()
        }
        .sheet(isPresented: $creatingSavings) {
            AmountVisibilityGate { SavingsGoalEditor() }
        }
    }
}
