import SwiftUI

struct BackupRestoreView: View {
    @Environment(LedgerSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    let selection: BackupSelection
    let current: LedgerSnapshot?
    @Binding var hidden: Bool

    @State private var password = ""
    @State private var review: LedgerSession.Review?
    @State private var work: Task<Void, Never>?
    @State private var confirming = false
    @State private var error: String?
    @FocusState private var enteringPassword: Bool

    private var busy: Bool { work != nil || session.saving }

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    if let review {
                        preview(review.summary)
                    } else {
                        credentials
                    }
                }
                .listRowBackground(FolioTheme.card)
            }
            .scrollContentBackground(.hidden)
            .background(FolioTheme.canvas.ignoresSafeArea())
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(review == nil ? "从备份恢复" : "确认恢复").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(session.saving).accessibilityIdentifier("restore.cancel")
                }
                if review != nil {
                    ToolbarItem(placement: .primaryAction) { CreditVisibilityButton(hidden: $hidden).disabled(busy) }
                }
            }
            .interactiveDismissDisabled(session.saving)
            .alert(
                current == nil ? "使用这份备份？" : "替换当前账本？",
                isPresented: $confirming, presenting: review
            ) { candidate in
                Button(current == nil ? "恢复到新位置" : "替换并恢复", role: .destructive) {
                    restore(candidate)
                }
                Button("取消", role: .cancel) {}
            } message: { _ in
                Text(current == nil ? "原文件会保留在本机。" : "近期变动不会合并。请记住本次密码，撤回恢复时还需要它。")
            }
            .onDisappear {
                if !session.saving { work?.cancel() }
                password = ""
            }
        }
    }

    @ViewBuilder private var credentials: some View {
        Section {
            Label(selection.name, systemImage: "doc.badge.lock")
                .font(.subheadline).lineLimit(3).truncationMode(.middle)
            SecureField("备份密码", text: $password)
                .focused($enteringPassword).textInputAutocapitalization(.never).autocorrectionDisabled()
                .onSubmit { if !password.isEmpty { verify() } }
                .accessibilityIdentifier("restore.password")
        } header: {
            Text("解密备份")
        } footer: {
            Text("校验只在本机进行，确认恢复前不会改动账本。")
        }
        if let error {
            Section {
                Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red)
                    .accessibilityIdentifier("restore.problem")
            }
        }
        Section {
            Button {
                verify()
            } label: {
                HStack {
                    if work != nil { ProgressView() }
                    Text(work == nil ? "校验并预览" : "正在校验备份").fontWeight(.semibold)
                }.frame(maxWidth: .infinity, minHeight: 28)
            }
            .disabled(password.isEmpty || busy)
            .accessibilityIdentifier("restore.verify")
        }
    }

    @ViewBuilder private func preview(_ summary: BackupSummary) -> some View {
        Section {
            HStack(spacing: 12) {
                Image(systemName: "checkmark.shield.fill").font(.title).foregroundStyle(FolioTheme.accent)
                VStack(alignment: .leading, spacing: 4) {
                    Text("备份校验通过").font(.headline).accessibilityIdentifier("restore.verified")
                    Text(summary.createdAt.ledgerTime).font(.caption).foregroundStyle(.secondary)
                }
            }.padding(.vertical, 3)
            LabeledContent("备份账本", value: "\(summary.accountCount) 个账户 · \(summary.entryCount) 笔交易")
            if summary.savingsCount > 0 {
                money("备份储蓄 · \(summary.savingsCount) 个目标", summary.savingsFen, id: "restore.savings")
            }
            if summary.wishCount > 0 { LabeledContent("备份心愿", value: "\(summary.wishCount) 个") }
            if summary.importCount > 0 { LabeledContent("导入记录", value: "\(summary.importCount) 批") }
            money("可用现金", summary.cashFen, id: "restore.cash")
            if summary.debtFen != 0 { money("信用欠款", summary.debtFen, id: "restore.debt") }
            if summary.cardCreditFen != 0 { money("溢缴款", summary.cardCreditFen, id: "restore.cardCredit") }
        }
        Section {
            if let current {
                LabeledContent(
                    "当前账本",
                    value: "\(current.accounts.count + current.creditAccounts.count) 个账户 · \(current.entries.count) 笔交易"
                )
                if !current.savings.goals.isEmpty {
                    money(
                        "当前储蓄 · \(current.savings.goals.count) 个目标", current.savings.totalFen,
                        id: "restore.originalSavings")
                }
                if !current.wishes.isEmpty { LabeledContent("当前心愿", value: "\(current.wishes.count) 个") }
                money("当前可用现金", current.cashFen, id: "restore.originalCash")
                if current.creditDebtFen != 0 { money("当前信用欠款", current.creditDebtFen, id: "restore.originalDebt") }
                if current.cardCreditFen != 0 {
                    money("当前溢缴款", current.cardCreditFen, id: "restore.originalCardCredit")
                }
            }
            if summary.accountCount == 0 && summary.entryCount == 0 && summary.wishCount == 0
                && summary.savingsCount == 0
            {
                Label("这份备份中没有账户和交易。", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(Color.planWarning)
            }
        } footer: {
            Text(
                current == nil
                    ? "将在新位置恢复，原账本保留在本机。"
                    : "恢复会替换整个账本。folio 会先用本次密码加密保存当前账本，可在「备份与恢复」里撤回。")
            Text("自动分类规则会保留，重新授权后才会运行。")
        }
        Section {
            Button(role: .destructive) {
                confirming = true
            } label: {
                HStack {
                    if busy { ProgressView() }
                    Text(busy ? "正在恢复" : "恢复这份备份").fontWeight(.semibold)
                }.frame(maxWidth: .infinity, minHeight: 28)
            }
            .disabled(busy).accessibilityIdentifier("restore.apply")
        }
    }

    private func money(_ title: String, _ amount: Int64?, id: String) -> some View {
        LabeledContent(title) {
            Text(hidden ? "••••••" : amount.map(Yuan.format) ?? "待核对")
                .monospacedDigit().minimumScaleFactor(0.6).privacySensitive().accessibilityIdentifier(id)
        }
    }

    private func verify() {
        guard !busy else { return }
        enteringPassword = false
        error = nil
        let input = password
        work = Task {
            defer { work = nil }
            do {
                let validated = try await session.reviewBackup(selection.data, password: input)
                try Task.checkCancellation()
                password = input
                review = validated
            } catch {
                if !Task.isCancelled {
                    self.error = BackupError.invalid.message(for: error)
                    password = ""
                }
            }
        }
    }

    private func restore(_ candidate: LedgerSession.Review) {
        guard !busy else { return }
        let input = password
        password = ""
        work = Task {
            defer { work = nil }
            do {
                try await session.restoreBackup(candidate, password: input)
            } catch {
                self.error = BackupError.interrupted.message(for: error)
                review = nil
            }
        }
    }
}
