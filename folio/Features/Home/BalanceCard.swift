import SwiftUI

struct BalanceCard: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    let snapshot: LedgerSnapshot
    let hidden: Bool
    var estimated = false
    var toggleMask: (() -> Void)? = nil
    let showPlan: () -> Void
    let action: () -> Void
    var quickRecord: (() -> Void)? = nil

    private var empty: Bool { snapshot.isEmpty }
    private var period: String { snapshot.plan.window.usesPayday ? "发薪前" : "未来 30 天" }
    private var deficit: Bool { !hidden && (snapshot.plan.projection?.discretionaryFen ?? 0) < 0 }
    private var showEstimate: Bool { !hidden && estimated && snapshot.plan.projection != nil }
    private var label: String { showEstimate ? "预计可支配" : "可支配" }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if empty {
                Text("从添加账户开始")
                    .font(.title.bold())
                    .accessibilityIdentifier("home.discretionary")
                Text("记下当前余额，看看接下来每天能花多少。")
                    .font(FolioFont.detail)
                    .foregroundStyle(FolioTheme.secondaryText)
                    .padding(.top, 10)
            } else {
                heading
                balance
                breakdown.padding(.top, 6)
            }
            Spacer(minLength: empty ? 24 : 18)
            actions
        }
        .foregroundStyle(FolioTheme.text)
        .padding(.horizontal, FolioLayout.heroInset)
        .padding(.top, empty ? 24 : 10)
        .padding(.bottom, FolioLayout.heroInset)
        .frame(maxWidth: .infinity, minHeight: empty ? 188 : 244, alignment: .topLeading)
        .background { BalanceSurface(showRibbon: !typeSize.isAccessibilitySize && contrast == .standard) }
        .transaction { if hidden || reduceMotion { $0.animation = nil } }
    }

    private var heading: some View {
        HStack(spacing: typeSize.isAccessibilitySize ? 10 : 2) {
            Button(action: showPlan) {
                Text(typeSize >= .accessibility4 ? period + "\n" + label : period + label)
                    .font(FolioFont.headline)
                    .multilineTextAlignment(.leading)
                    .frame(minHeight: FolioLayout.minHit)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(hidden ? period + "还能花" : period + label + "金额")
            .accessibilityHint("查看资金计划和待付明细")
            .accessibilityIdentifier("home.plan")

            if let toggleMask {
                Button(action: toggleMask) {
                    Image(systemName: hidden ? "eye.slash" : "eye")
                        .font(.body.weight(.medium))
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .foregroundStyle(FolioTheme.secondaryText)
                        .frame(minWidth: FolioLayout.minHit, minHeight: FolioLayout.minHit)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(hidden ? "显示金额" : "隐藏金额")
                .accessibilityIdentifier("home.mask")
                .layoutPriority(1)
            }
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var balance: some View {
        if hidden {
            Text("••••••")
                .font(.system(.largeTitle, design: .rounded, weight: .bold))
                .accessibilityValue("金额已隐藏")
                .accessibilityIdentifier("home.discretionary")
        } else if !snapshot.accounts.isEmpty, let value = snapshot.plan.projection?.discretionaryFen {
            BalanceAmount(fen: value)
                .foregroundStyle(deficit ? FolioTheme.danger : FolioTheme.text)
                .contentTransition(reduceMotion ? .identity : .numericText())
                .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: value)
                .privacySensitive()
        } else {
            Text(snapshot.accounts.isEmpty ? "待添加现金账户" : "待核对")
                .font(.title.bold())
                .accessibilityIdentifier("home.discretionary")
        }
    }

    @ViewBuilder private var breakdown: some View {
        if let projection = snapshot.plan.projection, let daily = snapshot.plan.dailyFen {
            let days = snapshot.plan.window.days
            VStack(alignment: .leading, spacing: 10) {
                if deficit {
                    Text("\(days) 天 · 待付和预留超出余额")
                        .accessibilityIdentifier("home.deficit")
                } else {
                    let full = hidden ? "••••" : Yuan.format(daily)
                    let compact = full.hasSuffix(".00") ? String(full.dropLast(3)) : full
                    Text("\(days) 天 · 日均 \(compact)")
                        .accessibilityLabel("\(days) 天 · 日均 \(full)")
                        .accessibilityIdentifier("home.daily")
                }
                let caption = !hidden && projection.projectedCashFen < 0 ? "扣款后预计余额" : "扣完待付还剩"
                let projected = hidden ? "••••" : Yuan.format(projection.projectedCashFen)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 5) {
                        Text(caption)
                        Text(projected).accessibilityIdentifier("home.projected")
                    }.fixedSize()
                    VStack(alignment: .leading, spacing: 4) {
                        Text(caption)
                        ScrollView(.horizontal) {
                            Text(projected).fixedSize().accessibilityIdentifier("home.projected")
                        }
                    }
                }
                .font(FolioFont.detail)
                .foregroundStyle(FolioTheme.secondaryText)
                if showEstimate {
                    Text("如有未记支出，实际可用金额可能更低")
                        .font(FolioFont.caption)
                        .foregroundStyle(FolioTheme.secondaryText)
                        .accessibilityIdentifier("home.estimate")
                }
            }
            .monospacedDigit()
            .font(.body.weight(.medium))
            .privacySensitive()
        } else {
            Text(snapshot.accounts.isEmpty ? "添加现金或银行卡账户后自动计算" : "请在资金计划中核对待付项目")
                .font(FolioFont.detail)
                .foregroundStyle(FolioTheme.secondaryText)
        }
    }

    @ViewBuilder private var actions: some View {
        if let quickRecord, !empty {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    controls(record: quickRecord)
                }
                .fixedSize(horizontal: true, vertical: false)
                VStack(spacing: 8) {
                    controls(record: quickRecord)
                }
                .frame(maxWidth: .infinity)
                .buttonStyle(BalanceActionStyle(expanded: true))
            }
            .buttonStyle(BalanceActionStyle())
        } else {
            Button(action: action) { Label("添加账户", systemImage: "plus") }
                .buttonStyle(BalanceActionStyle())
                .accessibilityIdentifier("home.firstAccount")
        }
    }

    @ViewBuilder private func controls(record: @escaping () -> Void) -> some View {
        Button(action: record) { Label("记一笔", systemImage: "plus") }
            .accessibilityIdentifier("home.newEntry")
        if snapshot.accounts.isEmpty {
            Button(action: action) { Label("添加账户", systemImage: "plus") }
                .accessibilityIdentifier("home.firstAccount")
        } else if deficit {
            Button(action: showPlan) { Label("查看计划", systemImage: "list.bullet") }
                .accessibilityIdentifier("home.reviewPlan")
        } else if snapshot.plan.projection == nil {
            Button(action: action) { Label("资金计划", systemImage: "list.bullet") }
                .accessibilityIdentifier("home.trial")
        } else {
            Button(action: action) { Label("买前试算", systemImage: "sparkles") }
                .accessibilityIdentifier("home.trial")
        }
    }
}

private struct BalanceAmount: View {
    let fen: Int64
    @ScaledMetric(relativeTo: .largeTitle) private var size: CGFloat = 42
    @ScaledMetric(relativeTo: .largeTitle) private var fractionSize: CGFloat = 30

    var body: some View {
        let value = Yuan.format(fen)
        ViewThatFits(in: .horizontal) {
            amount(value).fixedSize()
            amount(value, scale: 0.8).fixedSize()
            amount(value, scale: 0.63).fixedSize()
            amount(value, scale: 0.54).fixedSize()
            VStack(alignment: .leading, spacing: 4) {
                ScrollView(.horizontal) {
                    amount(value).fixedSize()
                }
                Label("左右滑动查看完整金额", systemImage: "arrow.left.and.right")
                    .font(FolioFont.caption)
                    .foregroundStyle(FolioTheme.secondaryText)
                    .accessibilityHidden(true)
            }
        }
    }

    private func amount(_ value: String, scale: CGFloat = 1) -> some View {
        var styled = AttributedString(value)
        if let point = styled.characters.lastIndex(of: ".") {
            styled[point...].font = Font.system(size: fractionSize * scale, weight: .bold, design: .rounded)
        }
        return Text(styled)
            .font(.system(size: size * scale, weight: .bold, design: .rounded))
            .monospacedDigit()
            .accessibilityLabel(value)
            .accessibilityIdentifier("home.discretionary")
    }
}

// Opaque capsules avoid nested interactive glass layers on iOS 26.3.
private struct BalanceActionStyle: ButtonStyle {
    var expanded = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(FolioFont.detail.weight(.semibold))
            .foregroundStyle(FolioTheme.text)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(maxWidth: expanded ? .infinity : nil, minHeight: 40)
            .background(FolioTheme.cardSecondary, in: Capsule())
            .overlay { Capsule().strokeBorder(FolioTheme.border, lineWidth: 1) }
            .opacity(configuration.isPressed ? 0.65 : 1)
            .frame(minHeight: FolioLayout.minHit)
            .contentShape(Rectangle())
    }
}

/// The two edges share one starting point at the bottom of the card.
private struct PocketEdge: Shape {
    let rise: CGFloat

    func path(in rect: CGRect) -> Path {
        var pocket = Path()
        pocket.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        pocket.addCurve(
            to: CGPoint(x: rect.maxX, y: rect.maxY - rise * rect.height),
            control1: CGPoint(x: rect.minX + rect.width * 0.44, y: rect.maxY),
            control2: CGPoint(x: rect.minX + rect.width * 0.64, y: rect.maxY - rise * rect.height * 0.42))
        pocket.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        pocket.closeSubpath()
        return pocket
    }
}

private struct BalanceSurface: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let showRibbon: Bool

    var body: some View {
        let dark = scheme == .dark
        let shape = RoundedRectangle(cornerRadius: FolioRadius.hero, style: .continuous)
        ZStack(alignment: .bottomTrailing) {
            FolioTheme.card
            if dark && contrast == .standard && !reduceTransparency {
                LinearGradient(colors: [FolioTheme.accent.opacity(0.09), .clear], startPoint: .topLeading, endPoint: .bottomTrailing)
            }
            if showRibbon {
                GeometryReader { proxy in
                    if proxy.size.width >= 328 {
                        ZStack {
                            PocketEdge(rise: 1)
                                .fill(LinearGradient(
                                    colors: [FolioTheme.accent, FolioTheme.ice, .white],
                                    startPoint: .bottomLeading, endPoint: UnitPoint(x: 1.15, y: -0.3)))
                                .shadow(color: reduceTransparency ? .clear : FolioTheme.accent.opacity(dark ? 0.55 : 0.14), radius: 12)
                            PocketEdge(rise: 0.79)
                                .fill(LinearGradient(
                                    colors: [FolioTheme.ice, FolioTheme.accent, FolioTheme.deep],
                                    startPoint: .top, endPoint: .bottomTrailing))
                        }
                        .frame(width: proxy.size.width * 0.46, height: min(proxy.size.height * 0.25, 62))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    }
                }
            }
        }
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(contrast == .increased ? FolioTheme.secondaryText : FolioTheme.border.opacity(0.5), lineWidth: 1)
        }
        .shadow(color: FolioTheme.shadow, radius: 10, y: 5)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}
