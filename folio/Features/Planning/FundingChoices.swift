import SwiftUI

/// Each confirmation uses the existing editor. A successful write retires
/// this plan so the next decision always starts from a fresh snapshot.
struct FundingChoices: View {
    let plan: FundingPlan
    let basis: FundingBasis
    let snapshot: LedgerSnapshot
    @Environment(\.scenePhase) private var phase
    @Environment(LedgerSession.self) private var ledger
    @State private var selection: Selection?

    private enum Selection: Identifiable {
        case savings(SavingsGoal, FundingOffer)
        case wish(Wish, FundingOffer)
        case newGoal(Int64)

        var id: String {
            switch self {
            case .savings(let goal, _): "savings.\(goal.id)"
            case .wish(let wish, _): "wish.\(wish.id)"
            case .newGoal: "new"
            }
        }
    }

    var body: some View {
        FolioCard(padding: 17) {
            VStack(alignment: .leading, spacing: 9) {
                Text("分给哪些目标").font(.headline).accessibilityAddTraits(.isHeader)
                ForEach(plan.savings) { item in
                    if let goal = basis.book.goals.first(where: { $0.id == item.id }),
                        let offer = FundingOffer(.savings(item.id), plan: plan, basis: basis)
                    {
                        Button {
                            selection = .savings(goal, offer)
                        } label: {
                            line("储蓄 · \(item.name)", amount: item.amountFen, icon: "banknote")
                        }
                        .accessibilityIdentifier("funding.savings.\(item.name)")
                    }
                }
                if plan.unassignedFen > 0 { unassigned }
                ForEach(plan.wishes) { item in
                    if let wish = basis.wishes.first(where: { $0.id == item.id }),
                        let offer = FundingOffer(.wish(item.id), plan: plan, basis: basis)
                    {
                        Button {
                            selection = .wish(wish, offer)
                        } label: {
                            line("心愿 · \(item.name)", amount: item.changeFen, icon: "heart")
                        }
                        .accessibilityIdentifier("funding.wish.\(item.name)")
                    }
                }
                FolioDivider(inset: 0)
                Text(note)
                    .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .buttonStyle(.plain)
        }
        .sheet(item: $selection) { target in
            AmountVisibilityGate {
                Group {
                    switch target {
                    case .savings(let goal, let offer):
                        SavingsMoneyEditor(goal: goal, snapshot: snapshot, mode: .reserve, funding: offer)
                    case .wish(let wish, let offer):
                        WishMoneyEditor(wish: wish, snapshot: snapshot, releasing: false, funding: offer)
                    case .newGoal(let amount):
                        SavingsGoalEditor(suggestedTarget: amount)
                    }
                }
                .privacySensitive()
                .opacity(phase == .active ? 1 : 0)
                .accessibilityHidden(phase != .active)
            }
        }
        .onChange(of: phase) { if phase == .background { selection = nil } }
        .onChange(of: ledger.analysisKey) {
            if !ledger.saving && ledger.analysisKey?.revision != basis.revision { selection = nil }
        }
    }

    private var note: String {
        if plan.savings.isEmpty && plan.wishes.isEmpty && candidates.isEmpty {
            return "新建目标只填入目标金额，不会自动存钱。建好后可在「储蓄」里选择存放账户。"
        }
        let order = plan.wishes.isEmpty ? "" : "先补本月储蓄，剩余按心愿优先级分配。"
        return order + "每次只确认一项，确认后按新余额重算。"
    }

    private var candidates: [SavingsGoal] {
        basis.book.goals.filter { FundingOffer(.unassigned($0.id), plan: plan, basis: basis) != nil }
    }

    @ViewBuilder private var unassigned: some View {
        let amount = plan.unassignedFen
        let goals = candidates
        if goals.isEmpty {
            Button {
                selection = .newGoal(amount)
            } label: {
                line("新建储蓄目标", amount: amount, icon: "plus.circle")
            }
            .accessibilityIdentifier("funding.newGoal")
        } else {
            Menu {
                ForEach(goals) { goal in
                    if let offer = FundingOffer(.unassigned(goal.id), plan: plan, basis: basis) {
                        Button("\(goal.draft.name) · \(Yuan.format(offer.maximumFen))") {
                            selection = .savings(goal, offer)
                        }
                    }
                }
                Button("新建储蓄目标", systemImage: "plus") { selection = .newGoal(amount) }
            } label: {
                line("选择储蓄目标", amount: amount, icon: "banknote")
            }
            .accessibilityIdentifier("funding.choose")
        }
    }

    private func line(_ name: String, amount: Int64, icon: String) -> some View {
        HStack(spacing: 9) {
            Image(systemName: icon).foregroundStyle(FolioTheme.accent).frame(width: 22)
            Text(verbatim: name).foregroundStyle(.primary).multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            Text(Yuan.format(amount)).fontWeight(.semibold).monospacedDigit().foregroundStyle(FolioTheme.accent)
            Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
        }
        .font(.subheadline)
        .frame(minHeight: 44).contentShape(Rectangle())
    }
}
