import SwiftUI
import DiskTrackerCore

/// Tab 4: General settings — Launch at Login (prominent top card with status & System Settings approval link),
/// GitHub Releases Update Checker & one-click DMG downloader, customizable 4-tier refresh intervals,
/// units & Finder capacity alignment, and zero-telemetry privacy info.
public struct GeneralSettingsTab: View {
    @Bindable public var engine: DiskMonitorEngine

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // 1. Launch at Login (Prominent top card)
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Toggle("登录 macOS 时自动启动", isOn: Binding(
                            get: { engine.settings.launchAtLogin },
                            set: { engine.settings.launchAtLogin = $0 }
                        ))
                        .font(.system(size: 12.5, weight: .semibold))

                        Spacer()

                        Text(engine.launchAtLoginStatus.badgeText)
                            .font(.system(size: 10.5, weight: .medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(launchBadgeColor.opacity(0.14))
                            .foregroundStyle(launchBadgeColor)
                            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                    }

                    if engine.launchAtLoginStatus == .requiresApproval {
                        HStack {
                            Text("macOS 需要你在「登录项」中允许 DiskTracker 在后台运行。")
                                .font(.system(size: 11))
                                .foregroundStyle(.orange)
                            Spacer()
                            Button("前往系统设置") {
                                engine.openSystemLoginItemsSettings()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    } else {
                        Text("开启后每次开机/登录将静默常驻菜单栏，也可在托盘图标右键菜单中快速切换。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(12)
                .background(Color(nsColor: .controlBackgroundColor))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.08), lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: 10))

                // 2. GitHub Releases Update Checker & One-Click Installer
                VStack(alignment: .leading, spacing: 9) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("软件更新（GitHub Releases）")
                                .font(.system(size: 12.5, weight: .semibold))
                            Text("当前版本：v\(AppReleaseConfig.currentVersion)")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            engine.checkForUpdatesNow()
                        } label: {
                            if case .checking = engine.updateState {
                                ProgressView().controlSize(.mini).frame(width: 56)
                            } else {
                                Text("检查更新")
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isCheckingOrDownloading)
                    }

                    Toggle("每日自动检查新版本并在发现更新时提醒", isOn: Binding(
                        get: { engine.settings.autoCheckUpdates },
                        set: { engine.settings.autoCheckUpdates = $0 }
                    ))
                    .font(.system(size: 12))

                    updateStatusView
                }
                .padding(12)
                .background(Color(nsColor: .controlBackgroundColor))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.08), lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: 10))

                // 3. 4-Tier Customizable Refresh Intervals
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("分级刷新频率")
                            .font(.system(size: 12.5, weight: .semibold))
                        Spacer()
                        Text("系统休眠自动挂起")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }

                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("实时读写速度（R / W）")
                                .font(.system(size: 12))
                            Text("仅在开启读写模块或展开面板时运行")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Picker("", selection: Binding(
                            get: { engine.settings.refreshIntervals.ioSeconds },
                            set: { engine.settings.refreshIntervals.ioSeconds = $0 }
                        )) {
                            Text("1 秒（默认）").tag(1)
                            Text("2 秒").tag(2)
                            Text("5 秒").tag(5)
                        }
                        .labelsHidden()
                        .frame(width: 130)
                    }

                    HStack {
                        Text("磁盘温度")
                            .font(.system(size: 12))
                        Spacer()
                        Picker("", selection: Binding(
                            get: { engine.settings.refreshIntervals.tempSeconds },
                            set: { engine.settings.refreshIntervals.tempSeconds = $0 }
                        )) {
                            Text("5 秒（默认）").tag(5)
                            Text("10 秒").tag(10)
                            Text("30 秒").tag(30)
                            Text("60 秒").tag(60)
                        }
                        .labelsHidden()
                        .frame(width: 130)
                    }

                    HStack {
                        Text("磁盘空间（饼图 / 剩余）")
                            .font(.system(size: 12))
                        Spacer()
                        Picker("", selection: Binding(
                            get: { engine.settings.refreshIntervals.spaceSeconds },
                            set: { engine.settings.refreshIntervals.spaceSeconds = $0 }
                        )) {
                            Text("15 秒（默认）").tag(15)
                            Text("30 秒").tag(30)
                            Text("60 秒").tag(60)
                        }
                        .labelsHidden()
                        .frame(width: 130)
                    }

                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("SMART 寿命指标")
                                .font(.system(size: 12))
                            Text("通电时长 / 剩余寿命 / TBW / 0E 错误")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Picker("", selection: Binding(
                            get: { engine.settings.refreshIntervals.smartOption },
                            set: { engine.settings.refreshIntervals.smartOption = $0 }
                        )) {
                            ForEach(SmartRefreshOption.allCases) { opt in
                                Text(opt.displayLabel).tag(opt)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 130)
                    }
                }
                .padding(12)
                .background(Color(nsColor: .controlBackgroundColor))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.08), lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: 10))

                // 4. Units & Finder Capacity Alignment
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("温度单位")
                            .font(.system(size: 12))
                        Spacer()
                        Picker("", selection: Binding(
                            get: { engine.settings.useFahrenheit },
                            set: { engine.settings.useFahrenheit = $0 }
                        )) {
                            Text("摄氏度 (°C)").tag(false)
                            Text("华氏度 (°F)").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 170)
                        .controlSize(.small)
                    }

                    HStack {
                        Text("容量进制")
                            .font(.system(size: 12))
                        Spacer()
                        Picker("", selection: Binding(
                            get: { engine.settings.useBinaryUnits },
                            set: { engine.settings.useBinaryUnits = $0 }
                        )) {
                            Text("十进制 1000").tag(false)
                            Text("二进制 1024").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 170)
                        .controlSize(.small)
                    }

                    HStack {
                        Text("APFS 可用空间口径")
                            .font(.system(size: 12))
                        Spacer()
                        Picker("", selection: Binding(
                            get: { engine.settings.alignSpaceWithFinder },
                            set: { engine.settings.alignSpaceWithFinder = $0 }
                        )) {
                            Text("与访达一致").tag(true)
                            Text("严格物理剩余").tag(false)
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 170)
                        .controlSize(.small)
                    }
                }
                .padding(12)
                .background(Color(nsColor: .controlBackgroundColor))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.08), lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: 10))

                // 5. Privacy & Open Source Notice
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("DiskTracker v\(AppReleaseConfig.currentVersion) · MIT 开源协议")
                            .font(.system(size: 12, weight: .semibold))
                        Spacer()
                        Text("100% 原生 IOKit · 零遥测")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    Text("磁盘健康与 24h 温度快照（<50 KB）均严格存储于本机；仅在检查更新时访问 GitHub Releases 公开接口，绝不上传任何本地数据。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .padding(12)
                .background(Color(nsColor: .controlBackgroundColor))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.08), lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }
            .padding(16)
        }
    }

    private var launchBadgeColor: Color {
        switch engine.launchAtLoginStatus {
        case .enabled: return .green
        case .requiresApproval: return .orange
        case .disabled: return .secondary
        case .unavailable: return .red
        }
    }

    private var isCheckingOrDownloading: Bool {
        switch engine.updateState {
        case .checking, .downloading: return true
        default: return false
        }
    }

    @ViewBuilder
    private var updateStatusView: some View {
        switch engine.updateState {
        case .idle:
            EmptyView()
        case .checking:
            Text("正在连接 GitHub Releases 检查最新版本...")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        case .upToDate:
            HStack(spacing: 5) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text("当前已是最新版本（v\(AppReleaseConfig.currentVersion)）")
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
        case .updateAvailable(let release):
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("发现新版本：\(release.tagName)")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                    Spacer()
                    Button("GitHub 查看") {
                        engine.openReleasePage(release)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button("一键下载并打开") {
                        engine.downloadUpdate(release)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                if !release.releaseNotes.isEmpty {
                    Text(release.releaseNotes)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
            }
            .padding(8)
            .background(Color.accentColor.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        case .downloading(let release, let progress):
            HStack(spacing: 8) {
                ProgressView(value: progress)
                Text("下载 \(release.tagName) 中...")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        case .downloaded(let release, _):
            HStack(spacing: 5) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text("已下载并校验 \(release.tagName) 安装包，已在访达中打开。")
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
        case .error(let msg):
            Text(msg)
                .font(.system(size: 11))
                .foregroundStyle(.orange)
        }
    }
}
