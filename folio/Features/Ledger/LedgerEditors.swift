import SwiftUI

/// Compatibility wrapper forwarding to the redesigned QuickEntrySheet.
struct EntryEditor: View {
    let snapshot: LedgerSnapshot
    var initialID: String? = nil

    var body: some View {
        QuickEntrySheet(snapshot: snapshot, initialAccountID: initialID)
    }
}

struct AmountInput: View {
    @Binding var text: String
    let id: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text("¥").foregroundStyle(FolioTheme.accent.opacity(0.8))
                TextField("0.00", text: $text)
                    .accessibilityLabel("金额")
                    .accessibilityIdentifier(id)
                    .keyboardType(.decimalPad)
                    .monospacedDigit()
            }
            .font(.system(.largeTitle, design: .rounded, weight: .bold))
            .padding(.vertical, 8)
            if !text.isEmpty && Yuan.parse(text) == nil {
                Text("请输入有效金额，最多两位小数。").font(.footnote).foregroundStyle(FolioTheme.danger)
            }
        }
    }
}

struct LedgerForm<Fields: View>: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(LedgerSession.self) private var session
    @State private var issue: String?
    let title: String
    let canSave: Bool
    var saveTitle = "保存"
    @ViewBuilder let fields: () -> Fields
    let save: @MainActor (LedgerStore) async throws -> Void

    var body: some View {
        NavigationStack {
            Form {
                fields()
                    .listRowBackground(FolioTheme.card)
            }
            .scrollContentBackground(.hidden)
            .background(FolioTheme.canvas.ignoresSafeArea())
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .disabled(session.saving)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(session.saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saveTitle) {
                        Task {
                            do {
                                try await session.save(save)
                                dismiss()
                            } catch {
                                issue = messageForLedgerError(error)
                            }
                        }
                    }
                    .fontWeight(.semibold)
                    .accessibilityIdentifier("editor.save")
                    .disabled(!canSave || session.saving)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") {
                        UIApplication.shared.sendAction(
                            #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    }
                }
            }
            .alert("未能保存", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
                Button("好", role: .cancel) {}
            } message: {
                Text(issue ?? "")
            }
        }
        .interactiveDismissDisabled(session.saving)
    }
}
