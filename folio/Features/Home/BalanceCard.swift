import SwiftUI

struct BalanceCard: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var typeSize
    let snapshot: LedgerSnapshot
    let hidden: Bool
    let action: () -> Void

    private var empty: Bool { snapshot.isEmpty }

    private var amount: String {
        if empty { return "从账户开始" }
        if hidden { return "••••••" }
        if snapshot.accounts.isEmpty { return "未添加" }
        return snapshot.cashFen.map(Yuan.format) ?? "待核对"
    }

    var body: some View {
        let dark = colorScheme == .dark
        VStack(alignment: .leading, spacing: 6) {
            if !empty {
                Text("可用现金").font(.headline.weight(.medium))
            }
            Text(amount)
                .font(.system(size: empty ? 32 : 42, weight: .bold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.48)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 58)
                .padding(.top, empty ? 11 : 0)
                .accessibilityIdentifier("home.cash")
                .privacySensitive()
            if snapshot.creditAccounts.isEmpty {
                Text(empty ? "记下你现在的余额" : "共 \(snapshot.accounts.count) 个账户")
                    .font(.subheadline).foregroundStyle(.primary.opacity(0.67))
            } else {
                Text("信用欠款  \(hidden ? "••••" : (snapshot.creditDebtFen.map(Yuan.format) ?? "待核对"))")
                    .font(.subheadline.weight(.medium)).monospacedDigit().foregroundStyle(.primary.opacity(0.75))
                    .lineLimit(1).minimumScaleFactor(0.7).padding(.trailing, 72)
                    .accessibilityIdentifier("home.debt").privacySensitive()
            }
            Spacer(minLength: 18)
            Button(action: action) {
                Label(empty ? "添加账户" : "全部账单", systemImage: "arrow.up.right")
                    .labelStyle(TrailingSymbol())
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 17)
                    .frame(minHeight: 40)
                    .folioGlass()
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(empty ? "home.firstAccount" : "home.history")
        }
        .padding(.horizontal, 23)
        .padding(.vertical, 22)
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
