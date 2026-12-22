import SwiftUI

/// Secondary pages keep the same grouped surface without the overview's pocket.
struct LedgerBanner<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        FolioCard(padding: FolioLayout.heroInset) {
            VStack(alignment: .leading, spacing: 8) { content }
                .frame(maxWidth: .infinity, minHeight: 102, alignment: .leading)
        }
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
    }
}
