import SwiftUI

struct MerchantCenter: View {
    @Environment(LedgerSession.self) private var session
    @State private var review: MerchantBook.Review?
    @State private var editing: MerchantBook.Suggestion?
    @State private var removing: MerchantBook.Link?
    @State private var issue: String?

    var body: some View {
        AmountVisibilityGate {
            if case .ready(let snapshot) = session.state {
                List {
                    if let review {
                        content(review)
                    } else {
                        ProgressView()
                    }
                }
                .disabled(session.saving)
                .sheet(item: $editing) { seed in
                    if let review {
                        AmountVisibilityGate { MerchantEditor(review: review, seed: seed) }
                    }
                }
                .task(id: snapshot.revision) {
                    review = nil
                    editing = nil
                    removing = nil
                    let updated = await Self.prepare(snapshot)
                    if !Task.isCancelled { review = updated }
                }
            }
        }
        .privacySensitive()
        .navigationTitle("商户管理")
        .navigationBarTitleDisplayMode(.inline)
        .alert(
            "解除商户关联？",
            isPresented: Binding(
                get: { removing != nil }, set: { if !$0 { removing = nil } }
            ), presenting: removing
        ) { link in
            Button("解除关联", role: .destructive) { unlink(link) }
            Button("取消", role: .cancel) {}
        } message: { link in
            Text("“\(link.alias.original)”（\(link.alias.origin)）将不再关联到“\(link.name)”。原流水和凭据会保留。")
        }
        .alert("未能解除关联", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(issue ?? "")
        }
    }

    private nonisolated static func prepare(_ snapshot: LedgerSnapshot) async -> MerchantBook.Review {
        MerchantBook.Review(snapshot)
    }

    private func content(_ review: MerchantBook.Review) -> some View {
        Group {
            Section {
                Button("手动关联商户", systemImage: "link.badge.plus") {
                    editing = .init(name: "", aliases: [])
                }
                .disabled(review.available.isEmpty)
                .accessibilityIdentifier("merchants.add")
            } footer: {
                Text("关联只调整商户显示和统计。原始备注、凭据和记账规则都会保留，单笔修正优先。")
            }
            if !review.suggestions.isEmpty {
                Section {
                    ForEach(review.suggestions) { suggestion in
                        Button {
                            editing = suggestion
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(suggestion.name).font(FolioFont.headline)
                                Text(suggestion.aliases.map(\.original).joined(separator: "、"))
                                    .font(.footnote).foregroundStyle(FolioTheme.secondaryText).lineLimit(2)
                            }
                        }
                    }
                } header: {
                    Text("可能是同一家商户")
                } footer: {
                    Text("本机根据支付平台前缀和分店名提出建议，请逐项核对。")
                }
            }
            if !review.linked.isEmpty {
                Section("已确认的别名") {
                    ForEach(review.linked) { link in
                        HStack {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(link.name).font(FolioFont.headline)
                                Text("\(link.alias.origin) · \(link.alias.original)")
                                    .font(.footnote).foregroundStyle(FolioTheme.secondaryText)
                            }
                            Spacer()
                            Button("解除", role: .destructive) { removing = link }
                                .buttonStyle(.borderless)
                        }
                    }
                }
            } else if review.available.isEmpty {
                ContentUnavailableView(
                    "暂无可关联的商户", systemImage: "storefront",
                    description: Text("记录带有商户名的支出，或导入含完整商户名的账单后再查看。"))
            }
        }
    }

    private func unlink(_ link: MerchantBook.Link) {
        Task {
            do {
                try await session.save { try await $0.unlinkMerchant(link) }
            } catch {
                issue = messageForLedgerError(error)
            }
        }
    }
}

private struct MerchantEditor: View {
    let review: MerchantBook.Review
    @State private var name: String
    @State private var selected: Set<MerchantAlias>
    @State private var query = ""
    @State private var request = UUID()

    init(review: MerchantBook.Review, seed: MerchantBook.Suggestion) {
        self.review = review
        _name = State(initialValue: seed.name)
        _selected = State(initialValue: Set(seed.aliases))
    }

    var body: some View {
        let known = Set(review.linked.map(\.name)).sorted()
        let valid = !selected.isEmpty && cleaned(name).map(MerchantAlias.usable) == true
        LedgerForm(title: "核对商户别名", canSave: valid, saveTitle: "确认关联") {
            Section {
                TextField("统一显示的商户名", text: $name)
                    .accessibilityIdentifier("merchants.name")
                if !known.isEmpty {
                    Menu("选择已有商户") {
                        ForEach(known, id: \.self) { value in
                            Button(value) { name = value }
                        }
                    }
                }
            } footer: {
                Text("仅关联来源与原名完全相同的现有和后续支出。多份凭据的已确认商户不一致时，保留原显示。")
            }
            Section("已选 \(selected.count) 个原名") {
                ForEach(review.available.filter { selected.contains($0) }) { alias in
                    row(alias, checked: true)
                }
            }
            Section("其他原名") {
                TextField("搜索原名或来源", text: $query)
                ForEach(review.available.filter(matches)) { alias in
                    row(alias, checked: false)
                }
            }
        } save: { store in
            try await store.linkMerchants(selected, as: name, requestID: request)
        }
        .privacySensitive()
    }

    private func matches(_ alias: MerchantAlias) -> Bool {
        !selected.contains(alias)
            && (query.isEmpty || alias.original.localizedCaseInsensitiveContains(query) || alias.origin.contains(query))
    }

    private func row(_ alias: MerchantAlias, checked: Bool) -> some View {
        Button {
            if checked { selected.remove(alias) } else { selected.insert(alias) }
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(alias.original).foregroundStyle(FolioTheme.text)
                    Text("\(alias.origin) · \(review.counts[alias] ?? 0) 笔")
                        .font(.footnote).foregroundStyle(FolioTheme.secondaryText)
                }
                Spacer()
                Image(systemName: checked ? "checkmark.circle.fill" : "circle")
            }
        }
        .accessibilityAddTraits(checked ? .isSelected : [])
    }
}
