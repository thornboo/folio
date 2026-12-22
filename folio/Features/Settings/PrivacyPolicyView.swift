import SwiftUI

/// The same offline copy is available before opening a ledger and after setup.
struct PrivacyPolicyView: View {
    private static let sections: [String] = {
        guard let file = Bundle.main.url(forResource: "PrivacyPolicy", withExtension: "txt"),
            let text = try? String(contentsOf: file, encoding: .utf8)
        else { return [] }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: "\n\n").filter { !$0.isEmpty }
    }()

    private var publicURL: URL? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "FolioPrivacyPolicyURL") as? String,
            let url = URL(string: value), url.scheme?.lowercased() == "https",
            let host = url.host(), !host.isEmpty, url.user == nil, url.password == nil
        else { return nil }
        return url
    }

    var body: some View {
        List {
            if let publicURL {
                Link(destination: publicURL) {
                    Label("查看网页版隐私政策", systemImage: "safari")
                }
                .accessibilityIdentifier("privacy.web")
            }
            if Self.sections.isEmpty {
                Text("暂时无法读取本机隐私政策，请先暂停导入或分享个人数据。")
            }
            ForEach(Self.sections.indices, id: \.self) { index in
                let parts = Self.sections[index].split(separator: "\n", maxSplits: 1)
                Section {
                    if parts.count == 2 {
                        Text(verbatim: String(parts[1]))
                            .font(.body)
                            .lineSpacing(4)
                            .textSelection(.enabled)
                            .accessibilityIdentifier("privacy.section.\(index)")
                    }
                } header: {
                    Text(verbatim: String(parts.first ?? ""))
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .textCase(nil)
                }
                .listRowBackground(FolioTheme.card)
            }
        }
        .scrollContentBackground(.hidden)
        .folioCanvasBackground()
        .navigationTitle("隐私政策与数据使用")
        .navigationBarTitleDisplayMode(.inline)
    }
}
