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

enum FolioLayout {
    static let pageInset: CGFloat = 16
    static let widePageInset: CGFloat = 24
    static let maxContentWidth: CGFloat = 640
    static let heroInset: CGFloat = 20
    static let cardInset: CGFloat = 16
    static let sectionGap: CGFloat = 24
    static let rowGap: CGFloat = 12
    static let minHit: CGFloat = 44
    static let minActionHeight: CGFloat = 48
}

enum FolioTheme {
    // sRGB pairs mirror docs/design/tokens.json. UIKit resolves them for the active appearance.
    private static func color(_ light: UInt32, dark: UInt32) -> Color {
        Color(uiColor: UIColor { traits in
            let rgb = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(
                red: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 0xff) / 255,
                blue: CGFloat(rgb & 0xff) / 255, alpha: 1
            )
        })
    }

    static let canvas = color(0xF5F5F7, dark: 0x000000)
    static let card = color(0xFFFFFF, dark: 0x161618)
    static let cardSecondary = color(0xF1F1F4, dark: 0x252528)
    static let text = color(0x161618, dark: 0xF5F5F7)
    static let secondaryText = color(0x595962, dark: 0xB2B2BC)
    static let border = color(0xDCDCE1, dark: 0x38383C)
    static let accent = color(0x1C5FE8, dark: 0x408FFF)
    static let accentSoft = color(0xE5EEFF, dark: 0x122744)
    static let onAccentSoft = color(0x154EC4, dark: 0x85B9FF)
    static let actionFill = color(0x1C5FE8, dark: 0x1C5FE8)
    static let onAction = color(0xFFFFFF, dark: 0xFFFFFF)
    static let positive = color(0x006F48, dark: 0x52D693)
    static let refund = color(0x006B70, dark: 0x5ADAD8)
    static let transfer = color(0x4D5E80, dark: 0xACC8F2)
    static let warning = color(0x914900, dark: 0xFFB54F)
    static let danger = color(0xBA293B, dark: 0xFF7272)
    static let ice = color(0x82DBFF, dark: 0x82DBFF)
    static let deep = color(0x153DBA, dark: 0x153DBA)

    static let shadow = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? .clear : UIColor.black.withAlphaComponent(0.05)
    })
}

enum FolioFont {
    static let section = Font.title3.weight(.semibold)
    static let headline = Font.body.weight(.semibold)
    static let detail = Font.subheadline
    static let caption = Font.footnote
    static let amount = Font.system(.body, design: .rounded, weight: .semibold).monospacedDigit()
}

struct FolioPrimaryActionStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    var fullWidth = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(FolioFont.headline)
            .multilineTextAlignment(.center)
            .foregroundStyle(FolioTheme.onAction)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: FolioLayout.minActionHeight)
            .background(FolioTheme.actionFill, in: Capsule())
            .opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.5)
    }
}

// MARK: - Category & Account Visual Identity

struct FolioCategoryStyle {
    let symbol: String
    let color: Color

    static func forCategory(_ name: String?, kind: EntryKind = .expense, title: String = "") -> Self {
        if kind == .transfer {
            return Self(symbol: "arrow.left.arrow.right", color: FolioTheme.transfer)
        }
        if kind == .repayment {
            return Self(symbol: "creditcard.fill", color: FolioTheme.transfer)
        }
        if kind == .refund {
            return Self(symbol: "arrow.uturn.backward", color: FolioTheme.refund)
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
        case .bank: Self(symbol: "building.columns", color: FolioTheme.accent)
        case .wallet: Self(symbol: "wallet.bifold", color: FolioTheme.accent)
        case .cash: Self(symbol: "banknote", color: FolioTheme.accent)
        case .cashFund: Self(symbol: "banknote.fill", color: FolioTheme.transfer)
        case .payLater: Self(symbol: "creditcard", color: FolioTheme.accent)
        case .creditCard: Self(symbol: "creditcard.and.123", color: FolioTheme.accent)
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
        if isReversed { return FolioTheme.secondaryText }
        switch kind {
        case .income: return FolioTheme.positive
        case .refund: return FolioTheme.refund
        case .expense: return FolioTheme.text
        case .transfer, .repayment: return FolioTheme.transfer
        }
    }
}

// MARK: - Shared UI Components

struct FolioCard<Content: View>: View {
    @Environment(\.colorSchemeContrast) private var contrast
    var padding: CGFloat = FolioLayout.cardInset
    var cornerRadius: CGFloat = FolioRadius.card
    @ViewBuilder let content: () -> Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content()
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(FolioTheme.card, in: shape)
            .overlay {
                if contrast == .increased {
                    shape.strokeBorder(FolioTheme.secondaryText, lineWidth: 1)
                }
            }
    }
}

/// A neutral balance card for plans, accounts and statements. The caller
/// supplies the visible string so the hidden amount never enters the view tree.
struct FolioPlanSummary<Content: View>: View {
    let title: String
    let amount: String
    let amountID: String
    var tint: Color = FolioTheme.text
    var titleID: String? = nil
    var details: (() -> Void)? = nil
    @ViewBuilder let content: () -> Content

    private var value: some View {
        Text(amount)
            .fixedSize()
            .accessibilityIdentifier(amountID)
            .accessibilityValue(amount == "••••••" ? "金额已隐藏" : "")
    }

    var body: some View {
        FolioCard(padding: FolioLayout.heroInset) {
            VStack(alignment: .leading, spacing: FolioLayout.rowGap) {
                VStack(alignment: .leading, spacing: 6) {
                    Group {
                        if let details {
                            Button(action: details) {
                                HStack(spacing: 6) {
                                    Text(title)
                                    Image(systemName: "info.circle").font(FolioFont.detail)
                                }
                                .frame(minHeight: FolioLayout.minHit)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .padding(.vertical, -10)
                            .accessibilityHint("查看计算明细")
                            .accessibilityIdentifier(titleID ?? "plan.breakdown")
                        } else {
                            Text(title).accessibilityAddTraits(.isHeader)
                                .accessibilityIdentifier(titleID ?? amountID + ".title")
                        }
                    }
                    .font(FolioFont.headline)
                    .foregroundStyle(FolioTheme.secondaryText)

                    ViewThatFits(in: .horizontal) {
                        value.font(.system(.largeTitle, design: .rounded, weight: .bold))
                        value.font(.system(.title, design: .rounded, weight: .bold))
                        value.font(.system(size: 21, weight: .bold, design: .rounded))
                        ScrollView(.horizontal) { value.font(.system(.title2, design: .rounded, weight: .bold)) }
                    }
                    .monospacedDigit()
                    .foregroundStyle(tint)
                    .privacySensitive()
                }
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(FolioTheme.text)
        }
    }
}

/// Use two columns only when both complete figures fit at the user's text size.
struct FolioAmountPair: View {
    let leftTitle: String
    let leftValue: String
    let leftID: String
    let rightTitle: String
    let rightValue: String
    let rightID: String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: FolioLayout.cardInset) {
                metric(leftTitle, value: leftValue, id: leftID)
                    .fixedSize().frame(maxWidth: .infinity, alignment: .leading)
                metric(rightTitle, value: rightValue, id: rightID)
                    .fixedSize().frame(maxWidth: .infinity, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: FolioLayout.rowGap) {
                metric(leftTitle, value: leftValue, id: leftID)
                metric(rightTitle, value: rightValue, id: rightID)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func metric(_ title: String, value: String, id: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(FolioFont.detail).foregroundStyle(FolioTheme.secondaryText)
            FolioLedgerAmount(value)
                .font(FolioFont.amount)
                .foregroundStyle(FolioTheme.text)
                .accessibilityIdentifier(id)
                .accessibilityValue(value.first == "•" ? "金额已隐藏" : "")
        }
    }
}

struct FolioIconBadge: View {
    let symbol: String
    let color: Color
    var size: CGFloat = 38
    var iconScale: CGFloat = 0.44

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * iconScale, weight: .medium))
            .foregroundStyle(color)
            .frame(width: size, height: size)
            .background(FolioTheme.cardSecondary, in: Circle())
            .accessibilityHidden(true)
    }
}

/// A ledger value stays intact, including the sign and cents, at large text sizes.
struct FolioLedgerAmount: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            Text(text).fixedSize()
            Text(text).font(.system(size: 18, weight: .semibold, design: .rounded)).fixedSize()
            Text(text).font(.system(size: 15, weight: .semibold, design: .rounded)).fixedSize()
            ScrollView(.horizontal) { Text(text).fixedSize() }
        }
        .monospacedDigit()
        .privacySensitive()
    }
}

/// Put the value below the description when the two would compete for space.
struct FolioLedgerLine<Info: View, Value: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let symbol: String
    let tint: Color
    var disclosure = false
    @ViewBuilder let info: () -> Info
    @ViewBuilder let value: () -> Value

    private var description: some View {
        VStack(alignment: .leading, spacing: 4, content: info)
            .fixedSize(horizontal: false, vertical: true)
    }

    var body: some View {
        HStack(spacing: FolioLayout.rowGap) {
            FolioIconBadge(symbol: symbol, color: tint)
            ViewThatFits(in: .horizontal) {
                if !typeSize.isAccessibilitySize {
                    HStack(spacing: 8) {
                        description.frame(minWidth: 100, idealWidth: 120, maxWidth: .infinity, alignment: .leading)
                        VStack(alignment: .trailing, spacing: 4, content: value)
                            .fixedSize()
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    description
                    VStack(alignment: .leading, spacing: 4, content: value)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if disclosure {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(FolioTheme.secondaryText)
                    .accessibilityHidden(true)
            }
        }
        .foregroundStyle(FolioTheme.text)
        .multilineTextAlignment(.leading)
        .padding(.vertical, 10)
        .frame(minHeight: 66)
        .contentShape(Rectangle())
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

    private var heading: some View {
        Text(title)
            .font(FolioFont.section)
            .foregroundStyle(FolioTheme.text)
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private var detail: some View {
        if let subtitle {
            Text(subtitle)
                .font(FolioFont.detail)
                .foregroundStyle(FolioTheme.secondaryText)
        }
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                heading.fixedSize()
                detail.fixedSize()
                Spacer(minLength: 0)
                trailing().fixedSize()
            }
            VStack(alignment: .leading, spacing: 4) {
                heading
                detail
                trailing()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
                .frame(minWidth: FolioLayout.minHit, minHeight: FolioLayout.minHit)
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
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate
    let title: String
    var symbol: String? = nil
    var tint: Color = FolioTheme.accent
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if selected && differentiate {
                    Image(systemName: "checkmark")
                } else if let symbol {
                    Image(systemName: symbol)
                        .foregroundStyle(selected ? FolioTheme.onAccentSoft : tint)
                }
                Text(title)
                    .font(FolioFont.detail.weight(selected ? .semibold : .medium))
            }
            .font(FolioFont.caption.weight(.semibold))
            .foregroundStyle(selected ? FolioTheme.onAccentSoft : FolioTheme.text)
            .padding(.horizontal, 13)
            .padding(.vertical, 8)
            .background(selected ? FolioTheme.accentSoft : FolioTheme.cardSecondary, in: Capsule())
            .frame(minWidth: FolioLayout.minHit, minHeight: FolioLayout.minHit)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct FolioDivider: View {
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorSchemeContrast) private var contrast
    var inset: CGFloat = 50

    var body: some View {
        Rectangle()
            .fill(contrast == .increased ? FolioTheme.secondaryText : FolioTheme.border)
            .frame(height: contrast == .increased ? 1 : 1 / displayScale)
            .padding(.leading, inset)
            .accessibilityHidden(true)
    }
}

/// The dot is part of the original SF Rounded glyph, so it stays aligned as the font scales.
struct FolioWordmark: View {
    @ScaledMetric(relativeTo: .title2) private var size: CGFloat = 26

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: -size * 0.02) {
            Text(verbatim: "fol").tracking(-size * 0.02)
            Text(verbatim: "i")
                .overlay {
                    Text(verbatim: "i")
                        .foregroundStyle(FolioTheme.accent)
                        .mask(alignment: .top) { Rectangle().frame(height: size * 0.38) }
                }
            Text(verbatim: "o")
        }
        .font(.system(size: size, weight: .bold, design: .rounded))
        .foregroundStyle(FolioTheme.text)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "folio"))
        .accessibilityAddTraits([.isHeader, .isStaticText])
    }
}

struct FolioPageHeader<Trailing: View>: View {
    @ScaledMetric(relativeTo: .largeTitle) private var size: CGFloat = 30
    let title: String?
    @ViewBuilder let trailing: () -> Trailing

    init(_ title: String? = nil, @ViewBuilder trailing: @escaping () -> Trailing) {
        self.title = title
        self.trailing = trailing
    }

    @ViewBuilder private var heading: some View {
        if let title {
            Text(title)
                .font(.system(size: size, weight: .bold))
                .foregroundStyle(FolioTheme.text)
                .accessibilityAddTraits(.isHeader)
        } else {
            FolioWordmark()
        }
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: FolioLayout.rowGap) {
                heading.fixedSize()
                Spacer(minLength: 0)
                trailing().fixedSize()
            }
            VStack(alignment: .leading, spacing: 8) {
                heading
                trailing()
            }
        }
        .frame(maxWidth: .infinity, minHeight: FolioLayout.minHit, alignment: .leading)
        .padding(.horizontal, 4)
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
