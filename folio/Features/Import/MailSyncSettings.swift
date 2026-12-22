import SwiftUI
import UIKit

struct MailSyncSettings: View {
    let account: MailboxAccount
    @Environment(LedgerSession.self) private var ledger
    @State private var granting: StatementSource?
    @State private var issue: String?
    @State private var refreshStatus = UIApplication.shared.backgroundRefreshStatus

    private var track: MailboxTrack { ledger.mailSync.track(account) }

    var body: some View {
        Form {
            Section {
                Toggle("自动同步", isOn: Binding(get: { track.enabled }, set: { save($0, sources: []) }))
                    .disabled(account.sender.isEmpty && !track.enabled)
                    .accessibilityIdentifier("mail.sync.enabled")
                LabeledContent("主题包含", value: account.keyword)
                LabeledContent("发件人", value: account.sender.isEmpty ? "未指定" : account.sender)
            } header: {
                Text(account.maskedLogin)
            } footer: {
                if account.sender.isEmpty {
                    Text("请返回邮箱列表，在「…」中编辑邮箱，填写完整的发件人地址。未指定时仍可手动查找。")
                } else {
                    Text("首次查找近 30 天的邮件，之后只检查新增邮件。系统允许时在后台取邮件头，回到前台再下载匹配的邮件并在本机解析。关闭同步会同时撤销本邮箱的自动入账授权。")
                }
            }
            if track.enabled || track.lastCheck != nil || !track.pending.isEmpty {
                status
            }
            if track.enabled { posting }
        }
        .scrollContentBackground(.hidden)
        .folioCanvasBackground()
        .privacySensitive()
        .navigationTitle("邮箱同步")
        .navigationBarTitleDisplayMode(.inline)
        .onReceive(
            NotificationCenter.default.publisher(for: UIApplication.backgroundRefreshStatusDidChangeNotification)
        ) { _ in
            refreshStatus = UIApplication.shared.backgroundRefreshStatus
        }
        .alert(
            "允许自动入账？", isPresented: Binding(get: { granting != nil }, set: { if !$0 { granting = nil } }),
            presenting: granting
        ) { source in
            Button("取消", role: .cancel) {}
            Button("允许\(source.name)附件") {
                guard track.enabled else { return }
                save(true, sources: track.sources.union([source]))
            }.accessibilityIdentifier("mail.sync.confirm")
        } message: { source in
            Text("发件人地址可能被伪造。仅当你确信 \(account.sender) 的来源可靠时才授权。新收到的\(source.name)附件中符合文件规则的支出将自动入账，与其他渠道共用限额。")
        }
        .alert("未能更新同步设置", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(issue ?? "")
        }
    }

    private var status: some View {
        Section {
            LabeledContent("上次检查", value: track.lastCheck?.formatted(date: .abbreviated, time: .shortened) ?? "尚未检查")
            LabeledContent("待处理", value: "\(track.pending.count) 封")
            if track.enabled {
                Button {
                    ledger.mailSync.start(in: ledger, force: account.id)
                } label: {
                    HStack {
                        Text("立即同步")
                        if ledger.mailSync.running { ProgressView().controlSize(.small) }
                    }
                }.disabled(ledger.mailSync.running || ledger.saving).accessibilityIdentifier("mail.sync.now")
                if let error = track.issue {
                    Text(error).font(.subheadline).foregroundStyle(FolioTheme.danger)
                }
            }
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if track.enabled {
                    if ledger.appLock.enabled {
                        Text("应用锁开启时，后台无法检查邮件。解锁进入 folio 后可点「立即同步」。")
                    } else if refreshStatus == .restricted {
                        Text("打开 folio 后可检查新邮件，也可以点「立即同步」。")
                    } else if refreshStatus == .denied || ledger.mailSync.backgroundUnavailable {
                        Text("后台刷新暂不可用，打开 folio 后会继续检查。也可以点「立即同步」。")
                    } else {
                        Text("后台检查时间由系统安排。急需核对时请点「立即同步」。")
                    }
                }
                if track.enabled && track.hasMore { Text("还有邮件待检查，下次同步会继续。") }
                if !track.pending.isEmpty { Text("返回「邮件账单」可查看和处理这些邮件。") }
            }
        }
    }

    private var posting: some View {
        Section {
            ForEach(StatementSource.allCases, id: \.self) { source in
                Toggle(
                    source.name,
                    isOn: Binding(
                        get: { track.sources.contains(source) },
                        set: { enabled in
                            if enabled {
                                granting = source
                            } else {
                                save(true, sources: track.sources.subtracting([source]))
                            }
                        })
                ).accessibilityIdentifier("mail.sync.source.\(source.rawValue)")
            }
            NavigationLink {
                PostingRulesView()
            } label: {
                Label("管理自动入账规则", systemImage: "checklist")
            }
        } header: {
            Text("允许附件自动入账")
        } footer: {
            Text("仅处理单独授权且符合文件规则的支出。正文、还款摘要及异常账单留待核对。发件人地址可能被伪造，请谨慎授权。")
        }
    }

    private func save(_ enabled: Bool, sources: Set<StatementSource>) {
        do {
            try ledger.mailSync.configure(account, enabled: enabled, sources: sources, in: ledger)
        } catch { issue = MailboxError.message(error) }
    }
}
