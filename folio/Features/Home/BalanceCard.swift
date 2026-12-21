import SwiftUI

struct BalanceCard: View {
    @Environment(\.colorScheme) private var colorScheme
    let snapshot: LedgerSnapshot
    let hidden: Bool
    var estimated = false
    var toggleMask: (() -> Void)? = nil
    let showPlan: () -> Void
    let action: () -> Void
    var quickRecord: (() -> Void)? = nil

    private var empty: Bool { snapshot.isEmpty }

    private var balanceTitle: String {
        let period = snapshot.plan.window.usesPayday ? "发薪前" : "未来 30 天"
        if estimated && !hidden && snapshot.plan.projection != nil { return period + "预计可支配" }
        let negative = !hidden && (snapshot.plan.projection?.discretionaryFen ?? 0) < 0
        return period + (negative ? "可支配金额" : "还能花")
    }

    private var amount: String {
        if empty { return "从添加账户开始" }
        if hidden { return "••••••" }
        if snapshot.accounts.isEmpty { return "待添加现金账户" }
        return snapshot.plan.projection.map { Yuan.format($0.discretionaryFen) } ?? "待核对"
    }

    private var actionTitle: String {
        if snapshot.accounts.isEmpty { return "添加账户" }
        if snapshot.plan.projection == nil { return "资金计划" }
        return "买前试算"
    }

    var body: some View {
        let dark = colorScheme == .dark
        VStack(alignment: .leading, spacing: 10) {
            if !empty {
                HStack(spacing: 8) {
                    Button(action: showPlan) {
                        HStack(spacing: 5) {
                            Text(balanceTitle)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary.opacity(0.72))
                            Image(systemName: "chevron.right")
                                .font(.caption2.bold())
                                .foregroundStyle(.primary.opacity(0.38))
                        }
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("查看资金计划和待付明细")
                    .accessibilityIdentifier("home.plan")

                    if let toggleMask {
                        Button(action: toggleMask) {
                            Image(systemName: hidden ? "eye.slash" : "eye")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.primary.opacity(0.44))
                                .frame(minWidth: 28, minHeight: 28)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(hidden ? "显示金额" : "隐藏金额")
                        .accessibilityIdentifier("home.mask")
                    }
                    Spacer()
                }
            }

            Text(amount)
                .font(.system(size: empty ? 30 : 42, weight: .bold, design: .rounded))
                .tracking(-0.8)
                .monospacedDigit()
                .contentTransition(.numericText())
                .animation(.snappy(duration: 0.25), value: amount)
                .lineLimit(1)
                .minimumScaleFactor(0.48)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, empty ? 6 : 0)
                .accessibilityIdentifier("home.discretionary")
                .privacySensitive()

            if empty {
                Text("记下当前余额，3 秒看清接下来每天能花多少")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else if let projection = snapshot.plan.projection, let daily = snapshot.plan.dailyFen {
                VStack(alignment: .leading, spacing: 8) {
                    if projection.discretionaryFen < 0 && !hidden {
                        statPill("\(snapshot.plan.window.days) 天 · 待付和预留超出余额", id: "home.deficit")
                    } else {
                        statPill(
                            "\(snapshot.plan.window.days) 天 · 日均 \(hidden ? "••••" : Yuan.format(daily))",
                            id: "home.daily"
                        )
                    }
                    HStack(spacing: 5) {
                        Text(!hidden && projection.projectedCashFen < 0 ? "扣款后预计余额" : "扣完待付还剩")
                            .foregroundStyle(.secondary)
                        Text(hidden ? "••••" : Yuan.format(projection.projectedCashFen))
                            .fontWeight(.semibold)
                            .contentTransition(.numericText())
                            .foregroundStyle(.primary.opacity(0.86))
                            .accessibilityIdentifier("home.projected")
                    }
                    .font(.footnote)
                    .monospacedDigit()
                    .privacySensitive()
                    if estimated && !hidden {
                        Text("如有未记支出，实际可用金额可能更低")
                            .font(.footnote).foregroundStyle(.secondary)
                            .accessibilityIdentifier("home.estimate")
                            .privacySensitive()
                    }
                }
            } else {
                Text(snapshot.accounts.isEmpty ? "添加一个现金或银行卡账户后自动计算" : "点上方进入资金计划核对")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 12)

            HStack(spacing: 10) {
                if let quickRecord, !empty {
                    Button(action: quickRecord) {
                        Label("记一笔", systemImage: "plus")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 16)
                            .frame(minHeight: 38)
                            .folioGlass()
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("home.newEntry")
                }

                Button(action: action) {
                    Label(actionTitle, systemImage: snapshot.accounts.isEmpty ? "plus" : "sparkles")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 16)
                        .frame(minHeight: 38)
                        .folioGlass()
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(snapshot.accounts.isEmpty ? "home.firstAccount" : "home.trial")
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, 20)
        .padding(.bottom, 20)
        .frame(minHeight: 206, alignment: .topLeading)
        .background {
            FolioTitaniumCardSurface()
        }
        .clipShape(.rect(cornerRadius: FolioRadius.hero, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: FolioRadius.hero, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: dark
                            ? [.white.opacity(0.24), .white.opacity(0.06), .white.opacity(0.11)]
                            : [.white, Color.black.opacity(0.06), Color.black.opacity(0.09)],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
        }
        .shadow(color: dark ? .clear : Color.black.opacity(0.07), radius: 18, y: 9)
        .shadow(color: dark ? .clear : Color.black.opacity(0.03), radius: 3, y: 1)
    }

    private func statPill(_ text: String, id: String) -> some View {
        let dark = colorScheme == .dark
        let fillColor: Color = dark ? Color.white.opacity(0.08) : Color.black.opacity(0.045)
        let strokeColor: Color = dark ? Color.white.opacity(0.10) : Color.black.opacity(0.05)
        return Text(text)
            .font(.caption.weight(.semibold))
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(fillColor, in: Capsule())
            .overlay {
                Capsule().strokeBorder(strokeColor, lineWidth: 0.75)
            }
            .accessibilityIdentifier(id)
            .privacySensitive()
    }
}

extension View {
    // Two interactive glass layers can trap in SwiftUI's SDF renderer when
    // returning to this tab after closing an imported expense on iOS 26.3.
    fileprivate func folioGlass() -> some View {
        background(.thinMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(.primary.opacity(0.1)))
    }
}

/// Minimalist ceramic-white (light) and brushed-black-titanium (dark) card surface inspired by Apple Card.
struct FolioTitaniumCardSurface: View {
    @Environment(\.colorScheme) private var colorScheme

    private var dark: Bool { colorScheme == .dark }

    private var baseStops: [Gradient.Stop] {
        if dark {
            return [
                .init(color: Color(red: 0.135, green: 0.138, blue: 0.148), location: 0.0),
                .init(color: Color(red: 0.085, green: 0.088, blue: 0.096), location: 0.52),
                .init(color: Color(red: 0.055, green: 0.058, blue: 0.065), location: 1.0),
            ]
        }
        return [
            .init(color: Color(red: 1.0, green: 0.999, blue: 0.996), location: 0.0),
            .init(color: Color(red: 0.968, green: 0.966, blue: 0.960), location: 0.56),
            .init(color: Color(red: 0.935, green: 0.933, blue: 0.927), location: 1.0),
        ]
    }

    private var sheenStops: [Gradient.Stop] {
        [
            .init(color: .clear, location: 0.0),
            .init(color: .white.opacity(dark ? 0.045 : 0.42), location: 0.36),
            .init(color: .clear, location: 0.62),
            .init(color: .white.opacity(dark ? 0.025 : 0.18), location: 1.0),
        ]
    }

    var body: some View {
        ZStack {
            LinearGradient(stops: baseStops, startPoint: .topLeading, endPoint: .bottomTrailing)

            RadialGradient(
                colors: [Color.white.opacity(dark ? 0.09 : 0.95), .clear],
                center: UnitPoint(x: 0.12, y: 0.08),
                startRadius: 10,
                endRadius: 240
            )

            RadialGradient(
                colors: [
                    dark ? Color.white.opacity(0.045) : Color(red: 0.87, green: 0.865, blue: 0.855).opacity(0.45),
                    .clear,
                ],
                center: UnitPoint(x: 0.92, y: 0.92),
                startRadius: 8,
                endRadius: 210
            )

            LinearGradient(stops: sheenStops, startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        .accessibilityHidden(true)
    }
}
