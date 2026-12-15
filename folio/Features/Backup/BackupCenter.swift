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
        List {
            if let snapshot {
                LedgerBanner {
                    Label("本机账本", systemImage: "lock.fill")
                        .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                    Text(
                        "\(snapshot.accounts.count + snapshot.creditAccounts.count) 个账户 · \(snapshot.entries.count) 笔交易"
                    )
                    .font(.system(.title2, design: .rounded).bold()).minimumScaleFactor(0.72)
                    Text(
                        lastExportTime > 0
                            ? "上次导出 "
                                + Date(timeIntervalSince1970: lastExportTime).backupTime
                            : "这台设备还没有导出记录"
                    )
                    .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section {
                if snapshot != nil {
                    Button {
                        exporting = true
                    } label: {
                        row("导出加密备份", detail: "将整个账本保存到「文件」", symbol: "square.and.arrow.up")
                    }.buttonStyle(.plain).accessibilityIdentifier("backup.export")
                }
                Button {
                    picking = true
                } label: {
                    row("从文件恢复", detail: "选择备份，校验后再确认", symbol: "arrow.counterclockwise")
                }.buttonStyle(.plain).accessibilityIdentifier("backup.import")
            } footer: {
                Text(
                    snapshot == nil
                        ? "将从备份创建可用的账本。无法打开的原文件会留在本机。"
                        : "备份包含账户、交易、信用账单、资金计划、心愿单和导入记录。金额隐藏和小额消费阈值沿用本机设置。")
            }
            if !copies.isEmpty { localRecovery }
            Section {
                Label {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("只有你知道密码").font(.headline)
                        Text("folio 不保存密码。请将密码和备份分开保管，忘记密码后无法解密。")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "key.fill").foregroundStyle(.blue)
                }.padding(.vertical, 6)
            } footer: {
                Text("如需换机，请选择 iCloud 云盘或其他可从新设备访问的位置。备份不会自动更新。")
            }
        }
        .navigationTitle("备份与恢复")
        .navigationBarTitleDisplayMode(.large)
        .disabled(reading != nil || session.saving)
        .overlay {
            if reading != nil {
                ProgressView("正在读取备份").padding().background(.regularMaterial, in: .rect(cornerRadius: 18))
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
            Text("请保管好备份文件和密码。下次导出时可以设置新密码。")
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
            Text("删除后无法再用这份副本撤回恢复。当前账本和已导出的文件不受影响。")
        }
        .onAppear { refreshCopies() }
        .onDisappear { reading?.cancel() }
    }

    private func row(_ title: String, detail: String, symbol: String) -> some View {
        HStack(spacing: 15) {
            Image(systemName: symbol).font(.title3.weight(.medium)).foregroundStyle(.blue).frame(width: 26)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).fontWeight(.medium)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
        }
        .padding(.vertical, 7).foregroundStyle(.primary).contentShape(Rectangle())
    }

    private var localRecovery: some View {
        Section {
            ForEach(copies, id: \.self) { copy in
                let created = try? copy.resourceValues(forKeys: [.creationDateKey]).creationDate
                Button {
                    read(copy, local: true)
                } label: {
                    row(
                        "恢复前的账本", detail: created?.backupTime ?? "加密副本",
                        symbol: "clock.arrow.circlepath")
                }
                .buttonStyle(.plain).accessibilityIdentifier("backup.previous")
                .swipeActions {
                    Button("删除", role: .destructive) { removing = copy }
                }
            }
        } header: {
            Text("本机恢复副本")
        } footer: {
            Text("使用上次恢复时输入的密码。再次恢复成功后，此处会保留本次替换前的账本。")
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

extension Date {
    var backupTime: String {
        formatted(.dateTime.year().month().day().hour().minute().locale(Locale(identifier: "zh_CN")))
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
