import SwiftUI
import DiskTrackerCore

/// 352pt Popover root view (strictly capped <= 540pt total height):
/// - Clean single-line top bar (`N 块磁盘在线` + refresh interval summary + refresh button)
/// - Accordion focus list remembering the user's last expanded disk by hardware ID
/// - Generous bottom action bar with `⚙ 偏好设置 ⌘,` on bottom-left + `复制报告` & `退出` on bottom-right
public struct PopoverRootView: View {
    @Bindable public var engine: DiskMonitorEngine
    public let onOpenSettings: () -> Void
    public let onQuit: () -> Void

    @ViewState private var selectedRanges: [String: TempHistoryRange] = [:]
    @ViewState private var confirmEjectDiskID: String?
    @ViewState private var confirmTimeoutTask: DispatchWorkItem?
    @ViewState private var copiedAll = false
    @ViewState private var hoverCopy = false
    @ViewState private var hoverQuit = false

    public init(
        engine: DiskMonitorEngine,
        onOpenSettings: @escaping () -> Void,
        onQuit: @escaping () -> Void
    ) {
        self.engine = engine
        self.onOpenSettings = onOpenSettings
        self.onQuit = onQuit
    }

    private var freqSummary: String {
        let f = engine.settings.refreshIntervals
        return "IO \(f.ioSeconds)s · 温 \(f.tempSeconds)s · SMART \(f.smartOption.compactLabel)"
    }

    public var body: some View {
        let visibleDisks = engine.visiblePopoverDisks
        let expandedID = engine.currentExpandedDiskID
        let _ = engine.historyRevision

        VStack(spacing: 0) {
            // Single-line compact top bar (guaranteed no wrapping or long-name collision)
            HStack(spacing: 8) {
                if visibleDisks.count > 1 {
                    Text("\(visibleDisks.count) 块磁盘在线")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                } else if let only = visibleDisks.first {
                    Text(only.displayName)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                } else {
                    Text("DiskTracker")
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                Text(freqSummary)
                    .font(.system(size: 10.5, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()

                Button {
                    engine.refreshAllNow(forceSmart: true)
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11.5, weight: .medium))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("立即刷新全部磁盘（当前：\(freqSummary)）")
            }
            .padding(.horizontal, 12)
            .frame(height: 34)

            Divider()

            // Optional New Version Update Banner (shown only when a newer GitHub Release is detected)
            updateBanner

            // Accordion disk list (strictly capped so Popover total height <= 540pt)
            if visibleDisks.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "internaldrive")
                        .font(.system(size: 24))
                        .foregroundStyle(.secondary)
                    Text(engine.hasCompletedInitialScan ? "未检测到可见物理磁盘" : "正在扫描物理磁盘...")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 44)
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(spacing: 8) {
                        ForEach(visibleDisks) { disk in
                            let isExpanded = (disk.id == expandedID)
                            if isExpanded {
                                let range = selectedRanges[disk.id] ?? .h1
                                DiskCardView(
                                    disk: disk,
                                    settings: engine.settings,
                                    samples: engine.historyStore.samples(for: disk.id, range: range),
                                    selectedRange: range,
                                    isEjecting: engine.ejectingDiskIDs.contains(disk.id),
                                    ejectError: engine.ejectErrors[disk.id],
                                    isConfirmingEject: confirmEjectDiskID == disk.id,
                                    onRangeChanged: { selectedRanges[disk.id] = $0 },
                                    onOpenInFinder: { engine.openInFinder(disk) },
                                    onRequestEject: { triggerEjectConfirmation(for: disk.id) },
                                    onConfirmEject: { confirmAndEject(disk) },
                                    onCancelEject: { cancelEjectConfirmation() },
                                    onDismissEjectError: { engine.clearEjectError(for: disk.id) },
                                    onCopySmartReport: { engine.copySmartReport(for: [disk]) }
                                )
                            } else {
                                CollapsedDiskRow(
                                    disk: disk,
                                    settings: engine.settings,
                                    isEjecting: engine.ejectingDiskIDs.contains(disk.id),
                                    ejectError: engine.ejectErrors[disk.id],
                                    isConfirmingEject: confirmEjectDiskID == disk.id,
                                    onExpand: {
                                        withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                                            engine.setExpandedDisk(disk.id)
                                        }
                                    },
                                    onRequestEject: { triggerEjectConfirmation(for: disk.id) },
                                    onConfirmEject: { confirmAndEject(disk) },
                                    onCancelEject: { cancelEjectConfirmation() },
                                    onDismissEjectError: { engine.clearEjectError(for: disk.id) }
                                )
                            }
                        }
                    }
                    .padding(12)
                }
                .frame(maxHeight: 452)
            }

            Divider()

            // Generous bottom action bar with prominent Preferences button on bottom-left
            HStack(spacing: 8) {
                Button {
                    onOpenSettings()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "gearshape.fill")
                            .font(.system(size: 12))
                        Text("偏好设置")
                            .font(.system(size: 12, weight: .medium))
                        Text("⌘,")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 4)
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .keyboardShortcut(",", modifiers: .command)

                Spacer()

                Button(copiedAll ? "✓ 已复制" : "复制报告") {
                    engine.copySmartReport()
                    copiedAll = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { copiedAll = false }
                }
                .font(.system(size: 12))
                .buttonStyle(.plain)
                .foregroundStyle(hoverCopy ? .primary : .secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(hoverCopy ? Color.primary.opacity(0.07) : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .onHover { hoverCopy = $0 }

                Button("退出") {
                    onQuit()
                }
                .font(.system(size: 12))
                .buttonStyle(.plain)
                .foregroundStyle(hoverQuit ? .red : .secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(hoverQuit ? Color.red.opacity(0.10) : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .onHover { hoverQuit = $0 }
                .keyboardShortcut("q", modifiers: .command)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color.primary.opacity(0.03))
        }
        .frame(width: 352)
    }

    @ViewBuilder
    private var updateBanner: some View {
        switch engine.updateState {
        case .updateAvailable(let release):
            HStack(spacing: 8) {
                Image(systemName: "arrow.down.circle.fill")
                    .foregroundStyle(Color.accentColor)
                    .font(.system(size: 13))
                Text("发现新版本 \(release.tagName)")
                    .font(.system(size: 11.5, weight: .semibold))
                Spacer()
                Button("更新") {
                    engine.downloadUpdate(release)
                }
                .font(.system(size: 11, weight: .medium))
                .buttonStyle(.borderedProminent)
                .controlSize(.mini)

                Button("忽略") {
                    engine.ignoreUpdate(release)
                }
                .font(.system(size: 11))
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Color.accentColor.opacity(0.10))
            Divider()

        case .downloading(let release, _):
            HStack(spacing: 8) {
                ProgressView().controlSize(.mini)
                Text("正在下载 \(release.tagName) 安装包并校验 SHA-256...")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Color.accentColor.opacity(0.08))
            Divider()

        case .downloaded(let release, _):
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.system(size: 12))
                Text("\(release.tagName) 安装包已打开，拖入应用程序即可更新")
                    .font(.system(size: 11))
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Color.green.opacity(0.10))
            Divider()

        default:
            EmptyView()
        }
    }

    private func triggerEjectConfirmation(for diskID: String) {
        confirmTimeoutTask?.cancel()
        if confirmEjectDiskID == diskID {
            confirmEjectDiskID = nil
            return
        }
        withAnimation(.easeInOut(duration: 0.16)) {
            confirmEjectDiskID = diskID
        }
        let task = DispatchWorkItem {
            Task { @MainActor in
                withAnimation(.easeInOut(duration: 0.16)) {
                    confirmEjectDiskID = nil
                }
            }
        }
        confirmTimeoutTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 5.0, execute: task)
    }

    private func cancelEjectConfirmation() {
        confirmTimeoutTask?.cancel()
        withAnimation(.easeInOut(duration: 0.16)) {
            confirmEjectDiskID = nil
        }
    }

    private func confirmAndEject(_ disk: PhysicalDisk) {
        confirmTimeoutTask?.cancel()
        confirmEjectDiskID = nil
        engine.ejectDisk(disk)
    }
}
