import SwiftUI

struct BalanceCard: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var typeSize
    let snapshot: LedgerSnapshot
    let hidden: Bool
    let showPlan: () -> Void
    let action: () -> Void

    private var empty: Bool { snapshot.isEmpty }

    private var amount: String {
        if empty { return "从账户开始" }
        if hidden { return "••••••" }
        if snapshot.accounts.isEmpty { return "待添加现金账户" }
        return snapshot.plan.projection.map { Yuan.format($0.discretionaryFen) } ?? "待核对"
    }

    private var actionTitle: String {
        if snapshot.accounts.isEmpty { return "添加账户" }
        if hidden || snapshot.plan.projection == nil { return "资金计划" }
        return "试算一笔"
    }

    var body: some View {
        let dark = colorScheme == .dark
        VStack(alignment: .leading, spacing: 6) {
            if !empty {
                Button(action: showPlan) {
                    HStack(spacing: 6) {
                        Text(snapshot.plan.window.usesPayday ? "发薪前可支配" : "未来 30 天可支配")
                        Image(systemName: "chevron.right").font(.caption.bold())
                    }
                    .font(.headline.weight(.medium))
                    .padding(.vertical, 6).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("查看资金计划和待付明细")
                .accessibilityIdentifier("home.plan")
            }
            Text(amount)
                .font(.system(size: empty ? 32 : 42, weight: .bold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.48)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 58)
                .padding(.top, empty ? 11 : 0)
                .accessibilityIdentifier("home.discretionary")
                .privacySensitive()
            if empty {
                Text("记下你现在的余额")
                    .font(.subheadline).foregroundStyle(.primary.opacity(0.67))
            } else if let projection = snapshot.plan.projection, let daily = snapshot.plan.dailyFen {
                VStack(alignment: .leading, spacing: 5) {
                    if projection.discretionaryFen < 0 && !hidden {
                        Label("有资金缺口，请核对待付和预留", systemImage: "exclamationmark.circle")
                            .foregroundStyle(Color.planWarning)
                    } else {
                        Text("\(snapshot.plan.window.days) 天  ·  日均 \(hidden ? "••••" : Yuan.format(daily))")
                            .accessibilityIdentifier("home.daily")
                    }
                    HStack(spacing: 5) {
                        Text("预计现金余量")
                        Text(hidden ? "••••" : Yuan.format(projection.projectedCashFen))
                            .accessibilityIdentifier("home.projected")
                    }.font(.subheadline)
                }
                .font(.subheadline.weight(.medium)).foregroundStyle(.primary.opacity(0.76))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.65).padding(.trailing, 85)
                .privacySensitive()
            } else {
                Text(snapshot.accounts.isEmpty ? "添加余额后开始计算" : "请在资金计划中核对")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 18)
            Button(action: action) {
                Label(actionTitle, systemImage: "arrow.up.right")
                    .labelStyle(TrailingSymbol())
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 17)
                    .frame(minHeight: 40)
                    .folioGlass()
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(snapshot.accounts.isEmpty ? "home.firstAccount" : "home.trial")
        }
        .padding(.horizontal, 23)
        .padding(.top, empty ? 22 : 14)
        .padding(.bottom, 21)
        .frame(minHeight: 207, alignment: .topLeading)
        .background {
            ZStack {
                LinearGradient(
                    colors: dark
                        ? [Color(red: 0.15, green: 0.17, blue: 0.24), Color(red: 0.058, green: 0.069, blue: 0.12)]
                        : [.white, Color(red: 0.84, green: 0.89, blue: 1)],
                    startPoint: .topLeading, endPoint: .bottomTrailing)
                FoldedPaper()
                    .opacity(typeSize.isAccessibilitySize ? 0.35 : 1)
                    .accessibilityHidden(true)
            }
        }
        .clipShape(.rect(cornerRadius: 30, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 30, style: .continuous)
                .strokeBorder(.white.opacity(dark ? 0.19 : 0.85), lineWidth: 1)
        }
        .shadow(color: Color(red: 0.05, green: 0.09, blue: 0.22).opacity(dark ? 0.35 : 0.13), radius: 13, y: 7)
    }
}

private struct TrailingSymbol: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 7) {
            configuration.title
            configuration.icon.font(.caption.weight(.bold))
        }
    }
}

extension View {
    @ViewBuilder
    func folioGlass() -> some View {
        if #available(iOS 26.0, *) {
            glassEffect(.regular.interactive(), in: Capsule())
        } else {
            background(.thinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(.primary.opacity(0.1)))
        }
    }
}

/// Each fold uses the same vanishing point. The card scales without a raster asset.
private struct FoldedPaper: View {
    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 360, y: size.height / 207)
            let pivot = CGPoint(x: 267, y: 187)
            let ice = Color(red: 0.74, green: 0.83, blue: 1)
            let bright = Color(red: 0.17, green: 0.54, blue: 1)
            let blue = Color(red: 0.015, green: 0.27, blue: 1)
            let navy = Color(red: 0, green: 0.025, blue: 0.46)
            func draw(_ colors: [Color], from: CGPoint, to: CGPoint, path: (inout Path) -> Void) {
                var shape = Path()
                shape.move(to: pivot)
                path(&shape)
                shape.closeSubpath()
                context.fill(shape, with: .linearGradient(Gradient(colors: colors), startPoint: from, endPoint: to))
                context.stroke(shape, with: .color(.white.opacity(0.52)), lineWidth: 0.75)
            }
            draw([.white, ice, .white], from: CGPoint(x: 309, y: 151), to: CGPoint(x: 343, y: 210)) { p in
                p.addLine(to: CGPoint(x: 381, y: 69))
                p.addLine(to: CGPoint(x: 381, y: 229))
                p.addLine(to: CGPoint(x: 93, y: 229))
                p.addQuadCurve(to: pivot, control: CGPoint(x: 229, y: 202))
            }
            draw([ice, .white, bright], from: CGPoint(x: 231, y: 124), to: CGPoint(x: 264, y: 190)) { p in
                p.addCurve(
                    to: CGPoint(x: 222, y: 143), control1: CGPoint(x: 222, y: 157), control2: CGPoint(x: 218, y: 155))
                p.addQuadCurve(to: CGPoint(x: 282, y: 98), control: CGPoint(x: 224, y: 126))
            }
            draw([.white, bright, blue], from: CGPoint(x: 243, y: 113), to: CGPoint(x: 304, y: 133)) { p in
                p.addCurve(
                    to: CGPoint(x: 263, y: 91), control1: CGPoint(x: 263, y: 149), control2: CGPoint(x: 248, y: 106))
                p.addQuadCurve(to: CGPoint(x: 336, y: 44), control: CGPoint(x: 276, y: 72))
            }
            draw([.white, ice, .white], from: CGPoint(x: 299, y: 123), to: CGPoint(x: 335, y: 163)) { p in
                p.addLine(to: CGPoint(x: 385, y: 41))
                p.addLine(to: CGPoint(x: 385, y: 123))
                p.addQuadCurve(to: pivot, control: CGPoint(x: 324, y: 154))
            }
            draw([bright, blue, navy, blue], from: CGPoint(x: 293, y: 66), to: CGPoint(x: 356, y: 91)) { p in
                p.addCurve(
                    to: CGPoint(x: 334, y: -14), control1: CGPoint(x: 279, y: 170), control2: CGPoint(x: 306, y: 65))
                p.addLine(to: CGPoint(x: 380, y: -14))
                p.addLine(to: CGPoint(x: 380, y: 55))
                p.addQuadCurve(to: pivot, control: CGPoint(x: 313, y: 124))
            }
            draw([ice, bright, blue], from: CGPoint(x: 167, y: 205), to: CGPoint(x: 230, y: 167)) { p in
                p.addLine(to: CGPoint(x: 227, y: 155))
                p.addQuadCurve(to: CGPoint(x: 149, y: 196), control: CGPoint(x: 178, y: 159))
            }
            draw([.white, bright, blue, navy, bright], from: CGPoint(x: 169, y: 172), to: CGPoint(x: 181, y: 218)) {
                p in
                p.addQuadCurve(to: CGPoint(x: 55, y: 221), control: CGPoint(x: 171, y: 172))
                p.addQuadCurve(to: pivot, control: CGPoint(x: 213, y: 214))
            }
        }
    }
}
