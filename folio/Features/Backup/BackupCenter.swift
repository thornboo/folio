import SwiftUI

struct BackupCenter: View {
    @Environment(LedgerSession.self) private var session
    @AppStorage("maskAmounts") private var hidden = false
    @AppStorage("lastExportTime") private var lastExportTime = 0.0
    let snapshot: LedgerSnapshot?

    @State private var exporting = false
    @State private var picking = false
    @State private var reading: Task<Void, Never>?
    @State private var selected: BackupSelection?
    @State private var copies: [URL] = []
    @State private var removing: URL?
    @State private var error: String?
    @State private var exported = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let snapshot {
                    LedgerBanner {
                        Label("本机加密账本", systemImage: "lock.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(FolioTheme.accent)
                        Text(
                            "\(snapshot.accounts.count + snapshot.creditAccounts.count) 个账户 · \(snapshot.entries.count) 笔交易"
                        )
                        .font(.system(.title2, design: .rounded, weight: .bold))
                        .minimumScaleFactor(0.72)
                        Text(
                            lastExportTime > 0
                                ? "上次导出 " + Date(timeIntervalSince1970: lastExportTime).ledgerTime
                                : "这台设备还没有导出记录"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }

                FolioCard(padding: 6, cornerRadius: 22) {
                    VStack(spacing: 0) {
                        if snapshot != nil {
                            Button {
                                exporting = true
                            } label: {
                                actionRow(
                                    "导出加密备份",
                                    detail: "保存完整账本到「文件」或 iCloud 云盘",
                                    symbol: "square.and.arrow.up.fill",
                                    color: FolioTheme.accent
                                )
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("backup.export")

                            FolioDivider(inset: 62)
                        }

                        Button {
                            picking = true
                        } label: {
                            actionRow(
                                "从备份文件恢复",
                                detail: "解密并预览核对后，再替换当前账本",
                                symbol: "arrow.counterclockwise",
                                color: FolioTheme.positive
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("backup.import")
                    }
                }

                if !copies.isEmpty {
                    localRecoverySection
                }

                FolioCard(padding: 16, cornerRadius: 20) {
                    HStack(alignment: .top, spacing: 12) {
                        FolioIconBadge(symbol: "key.fill", color: FolioTheme.accent, size: 38)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("只有你知道备份密码").font(.subheadline.weight(.bold))
                            Text("folio 不上传也不保存密码。请妥善保管密码与备份文件，忘记密码后无法解密。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .frame(maxWidth: 640)
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 32)
            .frame(maxWidth: .infinity)
        }
        .folioCanvasBackground()
        .navigationTitle("备份与恢复")
        .navigationBarTitleDisplayMode(.large)
        .disabled(reading != nil || session.saving)
        .overlay {
            if reading != nil {
                ProgressView("正在读取备份")
                    .padding(20)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
        }
        .sheet(isPresented: $exporting) {
            BackupExportView { date in
                lastExportTime = date.timeIntervalSince1970
                exported = true
            }
        }
        .sheet(item: $selected) { selection in
            BackupRestoreView(selection: selection, current: snapshot, hidden: $hidden)
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.data]) { result in
            switch result {
            case .success(let url): read(url, local: false)
            case .failure(let issue):
                if (issue as? CocoaError)?.code != .userCancelled { error = BackupError.unreadable.errorDescription }
            }
        }
        .alert("备份已导出", isPresented: $exported) {
            Button("好", role: .cancel) {}
        } message: {
            Text("请保管好备份文件和密码。")
        }
        .alert("无法处理备份", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(error ?? "")
        }
        .confirmationDialog(
            "删除本机的恢复副本？",
            isPresented: Binding(
                get: { removing != nil }, set: { if !$0 { removing = nil } }
            ), titleVisibility: .visible, presenting: removing
        ) { url in
            Button("删除副本", role: .destructive) {
                do {
                    try session.recoveryVault.remove(url)
                    refreshCopies()
                } catch { self.error = "未能删除副本，请重试。" }
            }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("删除后无法再用这份副本撤回上次恢复，当前账本不受影响。")
        }
        .onAppear { refreshCopies() }
        .onDisappear { reading?.cancel() }
    }

    private func actionRow(_ title: String, detail: String, symbol: String, color: Color) -> some View {
        HStack(spacing: 12) {
            FolioIconBadge(symbol: symbol, color: color, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.right").font(.caption2.bold()).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
    }

    private var localRecoverySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            FolioSectionHeader("本机恢复副本", subtitle: "上次替换前自动留存")
            FolioCard(padding: 6, cornerRadius: 22) {
                VStack(spacing: 0) {
                    ForEach(Array(copies.enumerated()), id: \.element) { index, copy in
                        let created = try? copy.resourceValues(forKeys: [.creationDateKey]).creationDate
                        HStack(spacing: 8) {
                            Button {
                                read(copy, local: true)
                            } label: {
                                actionRow(
                                    "恢复前的账本",
                                    detail: created?.ledgerTime ?? "加密副本",
                                    symbol: "clock.arrow.circlepath",
                                    color: FolioTheme.warning
                                )
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("backup.previous")

                            Button {
                                removing = copy
                            } label: {
                                Image(systemName: "trash")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .padding(10)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("删除副本")
                        }
                        if index < copies.count - 1 {
                            FolioDivider(inset: 62)
                        }
                    }
                }
            }
        }
    }

    private func refreshCopies() {
        do { copies = try session.recoveryVault.copies() } catch { self.error = "读取本机恢复副本失败，请重试。" }
    }

    private func read(_ url: URL, local: Bool) {
        guard reading == nil else { return }
        reading = Task {
            defer { reading = nil }
            do {
                let data = try await BackupFiles.read(url)
                try Task.checkCancellation()
                selected = BackupSelection(name: local ? "恢复前的账本" : url.lastPathComponent, data: data)
            } catch {
                if !Task.isCancelled { self.error = BackupError.unreadable.message(for: error) }
            }
        }
    }
}

struct BackupSelection: Identifiable {
    let id = UUID()
    let name: String
    let data: Data
}

extension BackupError {
    func message(for error: Error) -> String {
        if let failure = error as? BackupCipher.Failure { return failure.localizedDescription }
        if let failure = error as? BackupError { return failure.localizedDescription }
        return localizedDescription
    }
}
