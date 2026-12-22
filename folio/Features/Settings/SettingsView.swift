import SwiftUI

enum AppAppearance: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: "跟随系统"
        case .light: "浅色"
        case .dark: "深色"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

struct SettingsView: View {
    let snapshot: LedgerSnapshot
    @Binding var hidden: Bool
    @Binding var smallLimit: Int
    let present: (LedgerSheet) -> Void

    @AppStorage("appearanceMode") private var appearanceRaw = AppAppearance.system.rawValue
    @AppStorage("lastExportTime") private var lastExportTime = 0.0
    @State private var editingLimit = false

    private var appearance: Binding<AppAppearance> {
        Binding(
            get: { AppAppearance(rawValue: appearanceRaw) ?? .system },
            set: { appearanceRaw = $0.rawValue }
        )
    }

    private var appVersion: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "v\(short) (\(build))"
    }

    var body: some View {
        List {
            Section {
                Picker(selection: appearance) {
                    ForEach(AppAppearance.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                } label: {
                    Label("外观模式", systemImage: "circle.lefthalf.filled")
                }
                .accessibilityIdentifier("settings.appearance")

                Toggle(isOn: $hidden) {
                    Label("隐藏金额", systemImage: hidden ? "eye.slash" : "eye")
                }
                .accessibilityIdentifier("settings.mask")

                LabeledContent {
                    Text("简体中文").foregroundStyle(.secondary)
                } label: {
                    Label("语言", systemImage: "globe")
                }
            } header: {
                Text("外观与显示")
            }
            .listRowBackground(FolioTheme.card)

            Section("账本偏好") {
                NavigationLink(value: LedgerDestination.openingGuide) {
                    Label("开账向导", systemImage: "list.number")
                }
                .accessibilityIdentifier("settings.openingGuide")

                NavigationLink(value: LedgerDestination.ledgerMigration) {
                    Label("迁移 iCost 或鲨鱼记账", systemImage: "square.and.arrow.down")
                }
                .accessibilityIdentifier("settings.migration")

                Button {
                    present(.planningSettings)
                } label: {
                    HStack {
                        Label("资金计划设置", systemImage: "calendar.badge.clock")
                            .foregroundStyle(.primary)
                        Spacer()
                        Text(snapshot.plan.window.usesPayday ? "按发薪日" : "未来 30 天")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Image(systemName: "chevron.right")
                            .font(.caption2.bold())
                            .foregroundStyle(.tertiary)
                    }
                }
                .accessibilityIdentifier("settings.planning")

                Button {
                    editingLimit = true
                } label: {
                    HStack {
                        Label("小额消费上限", systemImage: "chart.bar")
                            .foregroundStyle(.primary)
                        Spacer()
                        Text(hidden ? "••••" : Yuan.format(Int64(smallLimit)))
                            .font(.subheadline)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Image(systemName: "chevron.right")
                            .font(.caption2.bold())
                            .foregroundStyle(.tertiary)
                    }
                }
                .accessibilityIdentifier("settings.smallLimit")
            }
            .listRowBackground(FolioTheme.card)

            Section("数据与安全") {
                NavigationLink(value: LedgerDestination.privacy) {
                    Label("隐私政策与数据使用", systemImage: "hand.raised")
                }
                .accessibilityIdentifier("settings.privacy")

                NavigationLink {
                    AppLockSettings()
                } label: {
                    Label("应用锁", systemImage: "lock.shield")
                }
                .accessibilityIdentifier("settings.appLock")

                NavigationLink(value: LedgerDestination.imports) {
                    HStack {
                        Label("账单导入", systemImage: "tray.and.arrow.down")
                        Spacer()
                        if !snapshot.imports.pending.isEmpty {
                            Text("\(snapshot.imports.pending.count) 笔待确认")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(FolioTheme.accent)
                        }
                    }
                }
                .accessibilityIdentifier("settings.imports")

                NavigationLink(value: LedgerDestination.backup) {
                    HStack {
                        Label("备份与恢复", systemImage: "externaldrive.badge.checkmark")
                        Spacer()
                        Text(lastExportTime > 0 ? "已导出过" : "未导出")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityIdentifier("home.backup")

                NavigationLink(value: LedgerDestination.models) {
                    Label("AI 与隐私", systemImage: "lock.shield")
                }
                .accessibilityIdentifier("settings.models")

                NavigationLink {
                    AmountVisibilityGate { ShortcutSettingsView(snapshot: snapshot) }
                } label: {
                    Label("Siri 与快捷指令", systemImage: "waveform")
                }
                .accessibilityIdentifier("settings.shortcuts")

                NavigationLink(value: LedgerDestination.rules) {
                    Label("自动分类", systemImage: "tag")
                }
                .accessibilityIdentifier("settings.rules")
            }
            .listRowBackground(FolioTheme.card)

            Section("关于") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(
                                    LinearGradient(
                                        colors: [Color(red: 0.24, green: 0.54, blue: 1.0), FolioTheme.accent],
                                        startPoint: .topLeading, endPoint: .bottomTrailing
                                    )
                                )
                                .frame(width: 48, height: 48)
                            Image(systemName: "book.pages.fill")
                                .font(.system(size: 22, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text("folio")
                                .font(.system(.title3, design: .rounded, weight: .bold))
                            Text(appVersion)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text("记账、规划和自动核对在本机完成。使用外部 AI 服务时，你可以先查看本次要发送的内容。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 6)
            }
            .listRowBackground(FolioTheme.card)
        }
        .scrollContentBackground(.hidden)
        .background(FolioTheme.canvas.ignoresSafeArea())
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $editingLimit) {
            AmountVisibilityGate { SmallLimitEditorSheet(limit: $smallLimit) }
        }
    }
}
