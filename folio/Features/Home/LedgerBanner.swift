import SwiftUI

/// Short companion card for destinations reached from the home balance.
struct LedgerBanner<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize
    @ViewBuilder let content: Content

    var body: some View {
        let dark = scheme == .dark
        VStack(alignment: .leading, spacing: 9) { content }
            .frame(maxWidth: .infinity, minHeight: 105, alignment: .leading)
            .padding(.trailing, typeSize.isAccessibilitySize ? 0 : 62)
            .padding(21)
            .background {
                LinearGradient(
                    colors: dark
                        ? [Color(red: 0.15, green: 0.17, blue: 0.24), Color(red: 0.06, green: 0.07, blue: 0.12)]
                        : [.white, Color(red: 0.86, green: 0.9, blue: 1)],
                    startPoint: .topLeading, endPoint: .bottomTrailing)
                FoldedPaper()
                    .mask {
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0.34),
                                .init(color: .white, location: 0.72),
                            ], startPoint: .leading, endPoint: .trailing)
                    }
                    .opacity(typeSize.isAccessibilitySize ? 0.15 : 1).accessibilityHidden(true)
            }
            .clipShape(.rect(cornerRadius: 26, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 26).strokeBorder(.white.opacity(dark ? 0.16 : 0.85))
            }
            .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
    }
}
