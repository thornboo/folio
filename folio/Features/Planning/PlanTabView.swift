import SwiftUI

struct PlanTabView: View {
    @Environment(\.horizontalSizeClass) private var widthClass
    let snapshot: LedgerSnapshot
    @Binding var hidden: Bool
    @Binding var segment: PlanSegment
    let present: (LedgerSheet) -> Void

    @State private var creatingWish = false
    @State private var creatingSavings = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: FolioLayout.cardInset) {
                FolioPageHeader("规划") {
                    HStack(spacing: 8) {
                        CreditVisibilityButton(hidden: $hidden)
                        if segment == .budget {
                            Button { present(.planningSettings) } label: {
                                Image(systemName: "gearshape")
                            }
                            .accessibilityLabel("计划设置")
                            .accessibilityIdentifier("plan.settings")
                        }
                        addButton.labelStyle(.iconOnly)
                    }
                    .buttonStyle(PlanToolStyle())
                }

                let openWishes = snapshot.wishes.count { $0.status.isOpen }
                Picker("规划视图", selection: $segment) {
                    Text("资金计划").tag(PlanSegment.budget)
                    Text("储蓄").tag(PlanSegment.savings)
                    Text(openWishes > 0 ? "心愿单 (\(openWishes))" : "心愿单").tag(PlanSegment.wishes)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("plan.segment")

                switch segment {
                case .budget:
                    PlanContent(snapshot: snapshot, hidden: $hidden, present: present) { segment = $0 }
                case .savings:
                    SavingsContent(
                        snapshot: snapshot, hidden: $hidden, creating: $creatingSavings,
                        onOpenSettings: { present(.planningSettings) })
                case .wishes:
                    WishlistContent(
                        snapshot: snapshot, hidden: $hidden, creating: $creatingWish,
                        onOpenSettings: { present(.planningSettings) })
                }
            }
            .frame(maxWidth: FolioLayout.maxContentWidth)
            .padding(.horizontal, widthClass == .regular ? FolioLayout.widePageInset : FolioLayout.pageInset)
            .padding(.top, 8)
            .padding(.bottom, 28)
            .frame(maxWidth: .infinity)
        }
        .id(segment)
        .folioCanvasBackground()
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $creatingWish) { WishEditor() }
        .sheet(isPresented: $creatingSavings) {
            AmountVisibilityGate { SavingsGoalEditor() }
        }
    }

    @ViewBuilder private var addButton: some View {
        switch segment {
        case .budget:
            Button("添加待付", systemImage: "plus") { present(.addBill) }
                .accessibilityIdentifier("plan.addBill")
        case .savings:
            Button("新建储蓄目标", systemImage: "plus") { creatingSavings = true }
                .accessibilityIdentifier("savings.add")
        case .wishes:
            Button("添加心愿", systemImage: "plus") { creatingWish = true }
                .accessibilityIdentifier("wishes.add")
        }
    }
}

private struct PlanToolStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.title3.weight(.medium))
            .foregroundStyle(FolioTheme.text)
            .frame(width: FolioLayout.minHit, height: FolioLayout.minHit)
            .background(FolioTheme.card, in: Circle())
            .contentShape(Circle())
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}
