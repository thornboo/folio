import SwiftUI

/// Companion ceramic / titanium banner card used on secondary feature headers (Wishlist, Backup).
struct LedgerBanner<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    @ViewBuilder let content: Content

    var body: some View {
        let dark = scheme == .dark
        VStack(alignment: .leading, spacing: 8) { content }
            .frame(maxWidth: .infinity, minHeight: 102, alignment: .leading)
            .padding(20)
            .background {
                FolioTitaniumCardSurface()
            }
            .clipShape(.rect(cornerRadius: FolioRadius.hero, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: FolioRadius.hero, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: dark
                                ? [.white.opacity(0.22), .white.opacity(0.05), .white.opacity(0.10)]
                                : [.white, Color.black.opacity(0.06), Color.black.opacity(0.09)],
                            startPoint: .topLeading, endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
            }
            .shadow(color: dark ? .clear : Color.black.opacity(0.06), radius: 14, y: 6)
            .shadow(color: dark ? .clear : Color.black.opacity(0.025), radius: 2, y: 1)
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
    }
}
