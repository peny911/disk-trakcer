import SwiftUI
import DiskTrackerCore

/// Tab 2: Physical disks management — per-disk Menu Bar Monitoring checkboxes,
/// clean draft-backed 3-character Short Tag editor, virtual disk filter, SMART channel status & Copy Report.
public struct DisksSettingsTab: View {
    @Bindable public var engine: DiskMonitorEngine
    @ViewState private var copiedDiskID: String?

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Color.accentColor)
                        .font(.system(size: 13))
                        .padding(.top, 1)
                    Text("勾选需要监控的硬盘，未勾选的硬盘不会出现在菜单栏（仍可在下拉面板查看或推出）。配置按硬件序列号持久保存，热插拔不漂移。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                .padding(10)
                .background(Color.accentColor.opacity(0.08))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.accentColor.opacity(0.25), lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: 9))

                if engine.disks.isEmpty {
                    Text(engine.hasCompletedInitialScan ? "未检测到可见物理磁盘" : "正在扫描系统物理磁盘...")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 30)
                } else {
                    if engine.monitoredMenuBarDisks.isEmpty {
                        HStack(spacing: 6) {
                            Image(systemName: "info.circle")
                                .font(.system(size: 11.5))
                            Text("当前未勾选任何硬盘，菜单栏已回退为极简硬盘锚点图标。")
                                .font(.system(size: 11.5))
                        }
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                    }

                    VStack(spacing: 8) {
                        ForEach(engine.disks) { disk in
                            diskRuleRow(disk)
                        }
                    }
                }

                Divider()
                    .padding(.vertical, 4)

                Toggle(isOn: Binding(
                    get: { engine.settings.showVirtualDisks },
                    set: { engine.settings.showVirtualDisks = $0 }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("显示虚拟磁盘（.dmg / 磁盘映像）")
                            .font(.system(size: 12, weight: .medium))
                        Text("默认关闭以保持下拉面板纯净（网络卷 SMB/NFS 与系统辅助卷始终过滤）")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(10)
                .background(Color(nsColor: .controlBackgroundColor))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.primary.opacity(0.08), lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: 9))
            }
            .padding(16)
        }
    }

    private func diskRuleRow(_ disk: PhysicalDisk) -> some View {
        let isMonitored = engine.settings.isMonitoredInMenuBar(disk)
        return HStack(spacing: 10) {
            Toggle("", isOn: Binding(
                get: { isMonitored },
                set: { engine.setDiskMonitoredInMenuBar(disk, monitored: $0) }
            ))
            .labelsHidden()
            .toggleStyle(.checkbox)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(disk.displayName)
                        .font(.system(size: 12.5, weight: .semibold))
                        .lineLimit(1)

                    if isMonitored {
                        Text("菜单栏已启用")
                            .font(.system(size: 10, weight: .medium))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.accentColor.opacity(0.16))
                            .foregroundStyle(Color.accentColor)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                    } else {
                        Text("仅面板可见")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                }

                Text("\(disk.smartChannel.rawValue) · \(disk.bsdName) · SN: \(SmartReportFormatter.maskSerial(disk.serialNumber))")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            HStack(spacing: 4) {
                Text("短标")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                ShortTagDraftField(
                    initialValue: engine.settings.shortTag(for: disk),
                    fallbackValue: disk.defaultShortTag
                ) { newTag in
                    engine.setDiskShortTag(disk, tag: newTag)
                }
            }

            if disk.smart != nil {
                Button(copiedDiskID == disk.id ? "✓" : "报告") {
                    engine.copySmartReport(for: [disk])
                    copiedDiskID = disk.id
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                        if copiedDiskID == disk.id { copiedDiskID = nil }
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("复制该盘脱敏 SMART 诊断报告")
            }
        }
        .padding(10)
        .background(isMonitored ? Color.accentColor.opacity(0.05) : Color(nsColor: .controlBackgroundColor))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(isMonitored ? Color.accentColor.opacity(0.35) : Color.primary.opacity(0.08), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}

/// Draft-backed 3-character short tag field so users can backspace completely without snapping back mid-edit.
private struct ShortTagDraftField: View {
    let initialValue: String
    let fallbackValue: String
    let onCommit: (String) -> Void

    @ViewState private var draft: String

    init(initialValue: String, fallbackValue: String, onCommit: @escaping (String) -> Void) {
        self.initialValue = initialValue
        self.fallbackValue = fallbackValue
        self.onCommit = onCommit
        self._draft = ViewState(initialValue: initialValue)
    }

    var body: some View {
        TextField(fallbackValue, text: $draft)
            .textFieldStyle(.roundedBorder)
            .font(.system(size: 11, design: .monospaced))
            .multilineTextAlignment(.center)
            .frame(width: 46)
            .onChange(of: draft) { _, newValue in
                let clipped = String(newValue.prefix(3)).uppercased()
                if clipped != newValue {
                    draft = clipped
                }
                if !clipped.isEmpty {
                    onCommit(clipped)
                }
            }
            .onSubmit {
                commitOrRestore()
            }
            .help("菜单栏短标（最多 3 个字符，留空回车恢复默认）")
    }

    private func commitOrRestore() {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if trimmed.isEmpty {
            draft = fallbackValue
            onCommit(fallbackValue)
        } else {
            draft = String(trimmed.prefix(3))
            onCommit(draft)
        }
    }
}
