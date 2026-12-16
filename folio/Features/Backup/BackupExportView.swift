import SwiftUI
import UniformTypeIdentifiers

private struct EncryptedDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.data] }
    let bytes: Data
    let suggestedName: String

    init(bytes: Data) {
        self.bytes = bytes
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyyMMdd-HHmmss"
        suggestedName = "folio-\(format.string(from: Date())).\(BackupFiles.fileExtension)"
    }

    init(configuration: ReadConfiguration) throws {
        // Input goes through BackupFiles' bounded, coordinated read.
        throw BackupError.unreadable
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: bytes)
    }
}

struct BackupExportView: View {
    @Environment(LedgerSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    let completed: (Date) -> Void

    @State private var password = ""
    @State private var confirmation = ""
    @State private var document: EncryptedDocument?
    @State private var exporting = false
    @State private var work: Task<Void, Never>?
    @State private var error: String?
    @FocusState private var field: Int?

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    Section {
                        SecureField("至少 8 个字符", text: $password)
                            .focused($field, equals: 1).submitLabel(.next).onSubmit { field = 2 }
                            .accessibilityIdentifier("backup.password")
                        SecureField("再次输入密码", text: $confirmation)
                            .focused($field, equals: 2).submitLabel(.done).onSubmit { field = nil }
                            .accessibilityIdentifier("backup.confirmPassword")
                    } header: {
                        Text("为这份备份设置密码")
                    } footer: {
                        Text("密码只用于这份备份。忘记密码后，即使是你本人也无法恢复。")
                    }
                    if let error {
                        Section { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(FolioTheme.danger) }
                    }
                    Section {
                        Button {
                            prepare()
                        } label: {
                            HStack {
                                if work != nil { ProgressView() }
                                Text(work == nil ? "选择保存位置" : "正在加密账本").fontWeight(.semibold)
                            }.frame(maxWidth: .infinity, minHeight: 28)
                        }
                        .disabled(password.isEmpty || confirmation.isEmpty || work != nil)
                        .accessibilityIdentifier("backup.chooseDestination")
                    } footer: {
                        Text("在「文件」中选择本机、iCloud 云盘或其他位置。导出文件的扩展名为 .foliobackup。")
                    }
                }
                .listRowBackground(FolioTheme.card)
            }
            .scrollContentBackground(.hidden)
            .background(FolioTheme.canvas.ignoresSafeArea())
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("导出加密备份").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.accessibilityIdentifier("backup.cancelExport")
                }
            }
            .fileExporter(
                isPresented: $exporting, document: document, contentTypes: [.data],
                defaultFilename: document?.suggestedName
            ) { result in
                document = nil
                switch result {
                case .success:
                    dismiss()
                    completed(Date())
                case .failure(let issue):
                    if (issue as? CocoaError)?.code != .userCancelled { error = "未能保存备份，请检查目标位置和可用空间。" }
                }
            } onCancellation: {
                document = nil
            }
            .onDisappear { work?.cancel() }
        }
    }

    private func prepare() {
        guard work == nil else { return }
        field = nil
        error = nil
        guard password == confirmation else {
            error = "两次密码不一致，请重新输入。"
            return
        }
        let input = password
        work = Task {
            defer { work = nil }
            do {
                let bytes = try await session.exportBackup(password: input)
                try Task.checkCancellation()
                password = ""
                confirmation = ""
                document = EncryptedDocument(bytes: bytes)
                exporting = true
            } catch {
                if !Task.isCancelled { self.error = BackupError.unavailable.message(for: error) }
            }
        }
    }
}
