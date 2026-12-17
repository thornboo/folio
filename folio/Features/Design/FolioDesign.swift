import SwiftUI
import UIKit

// MARK: - Theme Tokens

enum FolioRadius {
    /// Hero cards (`BalanceCard`, `LedgerBanner`)
    static let hero: CGFloat = 26
    /// Standard elevated content cards (`FolioCard`)
    static let card: CGFloat = 20
    /// Nested surfaces, buttons, keypad tiles, alert containers
    static let control: CGFloat = 14
}

enum FolioTheme {
    static let canvas = Color(
        uiColor: UIColor { traits in
            if traits.userInterfaceStyle == .dark {
                return .black
            }
            return UIColor(red: 0.961, green: 0.961, blue: 0.969, alpha: 1)
        }
    )

    static let card = Color(
        uiColor: UIColor { traits in
            if traits.userInterfaceStyle == .dark {
                return UIColor(red: 0.086, green: 0.086, blue: 0.094, alpha: 1)
            }
            return .white
        }
    )

    static let cardSecondary = Color(
        uiColor: UIColor { traits in
            if traits.userInterfaceStyle == .dark {
                return UIColor(red: 0.145, green: 0.145, blue: 0.158, alpha: 1)
            }
            return UIColor(red: 0.945, green: 0.945, blue: 0.955, alpha: 1)
        }
    )

    static let accent = Color(
        uiColor: UIColor { traits in
            if traits.userInterfaceStyle == .dark {
                return UIColor(red: 0.25, green: 0.56, blue: 1.0, alpha: 1)
            }
            return UIColor(red: 0.15, green: 0.41, blue: 0.96, alpha: 1)
        }
    )

    static let accentSoft = Color(
        uiColor: UIColor { traits in
            if traits.userInterfaceStyle == .dark {
                return UIColor(red: 0.25, green: 0.56, blue: 1.0, alpha: 0.18)
            }
            return UIColor(red: 0.15, green: 0.41, blue: 0.96, alpha: 0.11)
        }
    )

    static let positive = Color(
        uiColor: UIColor { traits in
            if traits.userInterfaceStyle == .dark {
                return UIColor(red: 0.19, green: 0.82, blue: 0.48, alpha: 1)
            }
            return UIColor(red: 0.07, green: 0.62, blue: 0.40, alpha: 1)
        }
    )

    static let danger = Color(
        uiColor: UIColor { traits in
            if traits.userInterfaceStyle == .dark {
                return UIColor(red: 1.0, green: 0.37, blue: 0.35, alpha: 1)
            }
            return UIColor(red: 0.88, green: 0.24, blue: 0.26, alpha: 1)
        }
    )

    static let warning = Color.planWarning

    static let border = Color(
        uiColor: UIColor { traits in
            if traits.userInterfaceStyle == .dark {
                return UIColor.white.withAlphaComponent(0.09)
            }
            return UIColor.black.withAlphaComponent(0.055)
        }
    )

    static let shadow = Color(
        uiColor: UIColor { traits in
            if traits.userInterfaceStyle == .dark {
                return .clear
            }
            return UIColor.black.withAlphaComponent(0.045)
        }
    )
}

// MARK: - Category & Account Visual Identity

struct FolioCategoryStyle {
    let symbol: String
    let color: Color

    static func forCategory(_ name: String?, kind: EntryKind = .expense, title: String = "") -> Self {
        if kind == .transfer {
            return Self(symbol: "arrow.left.arrow.right", color: Color(red: 0.24, green: 0.48, blue: 0.96))
        }
        if kind == .repayment {
            return Self(symbol: "creditcard.fill", color: Color(red: 0.36, green: 0.34, blue: 0.90))
        }
        if kind == .refund {
            return Self(symbol: "arrow.uturn.left.circle.fill", color: FolioTheme.positive)
        }
        if kind == .income {
            switch name {
            case "工资": return Self(symbol: "banknote.fill", color: FolioTheme.positive)
            case "奖金": return Self(symbol: "sparkles", color: Color(red: 0.92, green: 0.62, blue: 0.10))
            case "兼职": return Self(symbol: "briefcase.fill", color: Color(red: 0.08, green: 0.68, blue: 0.65))
            default: return Self(symbol: "arrow.down.left.circle.fill", color: FolioTheme.positive)
            }
        }
        if title.contains("咖啡") || title.localizedCaseInsensitiveContains("coffee") {
            return Self(symbol: "cup.and.saucer.fill", color: Color(red: 0.72, green: 0.44, blue: 0.22))
        }
        switch name {
        case "餐饮": return Self(symbol: "fork.knife", color: Color(red: 0.96, green: 0.47, blue: 0.18))
        case "交通": return Self(symbol: "tram.fill", color: Color(red: 0.15, green: 0.56, blue: 0.96))
        case "购物": return Self(symbol: "bag.fill", color: Color(red: 0.89, green: 0.28, blue: 0.56))
        case "居住": return Self(symbol: "house.fill", color: Color(red: 0.08, green: 0.64, blue: 0.62))
        case "娱乐": return Self(symbol: "gamecontroller.fill", color: Color(red: 0.55, green: 0.35, blue: 0.95))
        case "医疗": return Self(symbol: "cross.case.fill", color: Color(red: 0.90, green: 0.27, blue: 0.30))
        case "学习": return Self(symbol: "book.fill", color: Color(red: 0.26, green: 0.38, blue: 0.92))
        default: return Self(symbol: "ellipsis.circle.fill", color: Color(red: 0.45, green: 0.51, blue: 0.62))
        }
    }

    static func forAccount(_ kind: AccountKind) -> Self {
        switch kind {
        case .bank: Self(symbol: "creditcard.fill", color: Color(red: 0.15, green: 0.43, blue: 0.96))
        case .wallet: Self(symbol: "wallet.bifold.fill", color: Color(red: 0.06, green: 0.62, blue: 0.88))
        case .cash: Self(symbol: "banknote.fill", color: FolioTheme.positive)
        case .cashFund: Self(symbol: "building.columns.fill", color: Color(red: 0.88, green: 0.58, blue: 0.12))
        case .payLater: Self(symbol: "bag.fill", color: Color(red: 0.09, green: 0.52, blue: 0.98))
        case .creditCard: Self(symbol: "creditcard.and.123", color: Color(red: 0.40, green: 0.34, blue: 0.92))
        default: Self(symbol: kind.symbol, color: FolioTheme.accent)
        }
    }
}

extension LedgerEntry {
    var categoryStyle: FolioCategoryStyle {
        if isReversed {
            return FolioCategoryStyle(symbol: "arrow.uturn.backward.circle.fill", color: .secondary)
        }
        return FolioCategoryStyle.forCategory(primaryCategory, kind: kind, title: title)
    }

    var amountColor: Color {
        if isReversed { return .secondary }
        switch kind {
        case .income, .refund: return FolioTheme.positive
        case .expense, .transfer, .repayment: return .primary
        }
    }
}

// MARK: - Shared UI Components

struct FolioCard<Content: View>: View {
    var padding: CGFloat = 18
    var cornerRadius: CGFloat = FolioRadius.card
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(FolioTheme.card, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(FolioTheme.border, lineWidth: 1)
            }
            .shadow(color: FolioTheme.shadow, radius: 10, y: 4)
    }
}

struct FolioIconBadge: View {
    @Environment(\.colorScheme) private var scheme
    let symbol: String
    let color: Color
    var size: CGFloat = 40
    var iconScale: CGFloat = 0.44

    var body: some View {
        ZStack {
            Circle()
                .fill(color.opacity(scheme == .dark ? 0.20 : 0.13))
            Image(systemName: symbol)
                .symbolRenderingMode(.hierarchical)
                .font(.system(size: size * iconScale, weight: .semibold))
                .foregroundStyle(color)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct FolioSectionHeader<Trailing: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder let trailing: () -> Trailing

    init(_ title: String, subtitle: String? = nil, @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }) {
        self.title = title
        self.subtitle = subtitle
        self.trailing = trailing
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.headline.weight(.bold))
                .foregroundStyle(.primary)
            if let subtitle {
                Text(subtitle)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 6)
            trailing()
        }
    }
}

struct FolioProgressBar: View {
    let fraction: Double
    var tint: Color = FolioTheme.accent
    var height: CGFloat = 8

    private var clamped: Double { min(max(fraction, 0), 1) }

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(FolioTheme.cardSecondary)
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [tint.opacity(0.85), tint],
                            startPoint: .leading, endPoint: .trailing
                        )
                    )
                    .frame(width: max(clamped > 0 ? height : 0, proxy.size.width * clamped))
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

struct FolioHelpTip: View {
    let title: String
    let message: String
    @State private var showing = false

    var body: some View {
        Button {
            showing = true
        } label: {
            Image(systemName: "questionmark.circle")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(minWidth: 28, minHeight: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title)说明")
        .popover(isPresented: $showing) {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.headline)
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(18)
            .frame(maxWidth: 300, alignment: .leading)
            .presentationCompactAdaptation(.popover)
        }
    }
}

struct FolioChip: View {
    let title: String
    var symbol: String? = nil
    var tint: Color = FolioTheme.accent
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.caption.weight(.semibold))
                }
                Text(title)
                    .font(.subheadline.weight(selected ? .semibold : .medium))
                    .lineLimit(1)
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 8)
            .foregroundStyle(selected ? .white : .primary)
            .background(
                Capsule()
                    .fill(selected ? tint : FolioTheme.cardSecondary)
            )
            .overlay {
                if !selected {
                    Capsule().strokeBorder(FolioTheme.border, lineWidth: 1)
                }
            }
        }
        .buttonStyle(.plain)
    }
}

struct FolioDivider: View {
    var inset: CGFloat = 52

    var body: some View {
        Rectangle()
            .fill(FolioTheme.border)
            .frame(height: 1)
            .padding(.leading, inset)
    }
}

/// Clean single-row editorial header shared by all root tabs so content starts immediately without an empty top toolbar bar.
struct FolioPageHeader<Trailing: View>: View {
    let title: String
    var subtitle: String? = nil
    var roundedTitle: Bool = false
    @ViewBuilder let trailing: () -> Trailing

    init(
        _ title: String, subtitle: String? = nil, roundedTitle: Bool = false,
        @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }
    ) {
        self.title = title
        self.subtitle = subtitle
        self.roundedTitle = roundedTitle
        self.trailing = trailing
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 30, weight: .bold, design: roundedTitle ? .rounded : .default))
                    .tracking(roundedTitle ? -0.9 : -0.4)
                    .accessibilityAddTraits(.isHeader)
                if let subtitle {
                    Text(subtitle)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.horizontal, 2)
    }
}

// MARK: - Root Tabs

enum FolioTab: Int, CaseIterable, Hashable {
    case home
    case activity
    case plan
    case wallet

    var title: String {
        switch self {
        case .home: "总览"
        case .activity: "账单"
        case .plan: "规划"
        case .wallet: "资产"
        }
    }

    var symbol: String {
        switch self {
        case .home: "sparkles.rectangle.stack"
        case .activity: "list.bullet.rectangle.portrait"
        case .plan: "calendar.badge.clock"
        case .wallet: "creditcard"
        }
    }
}

// MARK: - Background Helper

extension View {
    func folioCanvasBackground() -> some View {
        background(FolioTheme.canvas.ignoresSafeArea())
    }
}
