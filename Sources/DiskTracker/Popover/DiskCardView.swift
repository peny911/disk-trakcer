import SwiftUI
import DiskTrackerCore

/// Expanded physical disk detail card:
/// - Full SMART card: Finder-aligned 3-segment donut, log-scaled R/W micro-bar, interactive 15m/1h/24h curve, deduplicated SMART 4-grid
/// - Graceful compact degraded card (`~156pt`) for non-SMART USB sticks / enclosures
/// - Proper Apple HIG Light & Dark card elevation + inline 2-step Eject confirmation + context menu
public struct DiskCardView: View {
    @Environment(\.colorScheme) private var colorScheme

    public let disk: PhysicalDisk
    public let settings: AppSettings
    public let samples: [TempSample]
    public let selectedRange: TempHistoryRange
    public let isEjecting: Bool
    public let ejectError: String?
    public let isConfirmingEject: Bool

    public let onRangeChanged: (TempHistoryRange) -> Void
    public let onOpenInFinder: () -> Void
    public let onRequestEject: () -> Void
    public let onConfirmEject: () -> Void
    public let onCancelEject: () -> Void
    public let onDismissEjectError: () -> Void
    public let onCopySmartReport: () -> Void

    @ViewState private var isHoveringCard = false
    @ViewState private var copiedFeedback = false

    private var thresholds: (warn: Int, alert: Int) {
        settings.tempThresholds(for: disk)
    }

    private var isTempAlert: Bool {
        guard let temp = disk.smart?.temperatureCelsius else { return false }
        return temp >= thresholds.alert
    }

    private var isTempWarm: Bool {
        guard let temp = disk.smart?.temperatureCelsius else { return false }
        return temp >= thresholds.warn && temp < thresholds.alert
    }

    private var hasCardCriticalAlert: Bool {
        (disk.smart?.hasCriticalSmartAlert ?? false) || isTempAlert
    }

    /// Temperature color depends strictly on thermal thresholds (never falsely turns 36°C red for a 0E error).
    private var tempColor: Color {
        if isTempAlert { return .red }
        if isTempWarm { return .orange }
        return .primary
    }

    private var cardBackground: Color {
        colorScheme == .dark ? Color.white.opacity(0.06) : Color.white.opacity(0.68)
    }

    private func criticalBannerText(for smart: SmartMetrics) -> String {
        if smart.mediaErrors > 0 {
            return "检测到介质错误 (0E: \(smart.mediaErrors)) · 请立即备份"
        }
        if smart.criticalWarning != 0 {
            return "检测到 SMART 严重告警 (0x\(String(smart.criticalWarning, radix: 16).uppercased())) · 请备份"
        }
        return "备用块偏低 (\(smart.availableSpare)%) · 建议尽快备份"
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // 1. Header Row (34pt, zero layout shift on hover)
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Image(systemName: disk.isInternal ? "internaldrive.fill" : "externaldrive.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        Text(disk.displayName)
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)
                        Text(settings.shortTag(for: disk))
                            .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.primary.opacity(0.06))
                            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                        if disk.isTimeMachine {
                            Text("TM")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(Color.green.opacity(0.85))
                                .clipShape(RoundedRectangle(cornerRadius: 3))
                        }
                    }

                    Text("\(disk.interfaceDescription) · \(ByteFormatter.formatCapacity(disk.space.totalBytes, binary: settings.useBinaryUnits))")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                HStack(spacing: 5) {
                    if disk.primaryMountURL != nil {
                        Button {
                            onOpenInFinder()
                        } label: {
                            Image(systemName: "folder")
                                .font(.system(size: 11))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .opacity(isHoveringCard ? 1.0 : 0.65)
                        .help("在访达中打开 \(disk.displayName)")
                    }

                    if disk.isExternal {
                        Button {
                            onRequestEject()
                        } label: {
                            if isEjecting {
                                ProgressView()
                                    .controlSize(.mini)
                                    .frame(width: 12, height: 12)
                            } else {
                                Image(systemName: "eject.fill")
                                    .font(.system(size: 10.5))
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isEjecting)
                        .help("安全推出 \(disk.displayName)")
                    }

                    if let tempC = disk.smart?.temperatureCelsius {
                        Text(ByteFormatter.formatTemperature(tempC, useFahrenheit: settings.useFahrenheit))
                            .font(.system(size: 15, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(tempColor)
                            .padding(.leading, 2)
                    }
                }
            }

            // 2. Inline 2-Step Eject Confirmation Bar (prevents accidental clicks!)
            if isConfirmingEject {
                HStack(spacing: 8) {
                    Text("确认安全推出「\(disk.displayName)」？")
                        .font(.system(size: 11.5))
                        .lineLimit(1)
                    Spacer()
                    Button("取消") {
                        onCancelEject()
                    }
                    .font(.system(size: 11))
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button("确认推出") {
                        onConfirmEject()
                    }
                    .font(.system(size: 11, weight: .medium))
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.primary.opacity(0.05))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(Color.primary.opacity(0.10), lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            // 3. Inline Busy-Process Eject Error Bar
            if let err = ejectError {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(.orange)
                        .font(.system(size: 12))
                    Text(err)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                    Spacer()
                    Button("忽略") {
                        onDismissEjectError()
                    }
                    .font(.system(size: 11))
                    .buttonStyle(.plain)
                    .foregroundStyle(.orange)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.orange.opacity(0.12))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(Color.orange.opacity(0.32), lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            // 4. 0E / Critical Warning Red Banner
            if let smart = disk.smart, smart.hasCriticalSmartAlert {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                    Text(criticalBannerText(for: smart))
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                    Spacer()
                    Button(copiedFeedback ? "✓ 已复制" : "复制报告") {
                        onCopySmartReport()
                        copiedFeedback = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { copiedFeedback = false }
                    }
                    .font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.red)
                    .foregroundStyle(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .buttonStyle(.plain)
                }
                .foregroundStyle(.red)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color.red.opacity(0.13))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(Color.red.opacity(0.35), lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            // 5. Finder-Aligned (or Strict Physical) Space Donut + Legend
            HStack(spacing: 12) {
                SpaceDonutView(space: disk.space, alignWithFinder: settings.alignSpaceWithFinder)

                VStack(alignment: .leading, spacing: 4) {
                    spaceLegendRow(
                        dotColor: donutAccentColor,
                        label: "已用空间",
                        value: ByteFormatter.formatCapacity(
                            settings.alignSpaceWithFinder ? disk.space.actualUsedBytes : disk.space.strictOccupiedBytes,
                            binary: settings.useBinaryUnits
                        ),
                        isBold: false
                    )
                    if !settings.alignSpaceWithFinder && disk.space.purgeableBytes > 0 {
                        purgeableSubRow(label: "↳ 其中可清除")
                    }
                    spaceLegendRow(
                        dotColor: Color.primary.opacity(0.16),
                        label: "可用空间",
                        value: ByteFormatter.formatCapacity(
                            disk.space.availableBytes(alignWithFinder: settings.alignSpaceWithFinder),
                            binary: settings.useBinaryUnits
                        ),
                        isBold: true
                    )
                    if settings.alignSpaceWithFinder && disk.space.purgeableBytes > 0 {
                        purgeableSubRow(label: "↳ 含可清除")
                    }
                }
            }

            // 6. Decoupled R / W Micro Throughput Bar (Log-scaled load fill so 200 KB/s doesn't peg to 100%)
            VStack(spacing: 5) {
                HStack {
                    let rIdle = disk.io.readBytesPerSec < IOMetrics.idleDeadzoneBytesPerSec
                    let wIdle = disk.io.writeBytesPerSec < IOMetrics.idleDeadzoneBytesPerSec
                    HStack(spacing: 4) {
                        Text("R")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(.secondary)
                        Text(ByteFormatter.formatPopoverSpeed(disk.io.readBytesPerSec))
                            .font(.system(size: 11.5, weight: rIdle ? .regular : .medium, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(rIdle ? .secondary : .primary)
                    }
                    Spacer()
                    HStack(spacing: 4) {
                        Text("W")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(.secondary)
                        Text(ByteFormatter.formatPopoverSpeed(disk.io.writeBytesPerSec))
                            .font(.system(size: 11.5, weight: wIdle ? .regular : .medium, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(wIdle ? .secondary : .primary)
                    }
                }

                GeometryReader { geo in
                    let total = disk.io.readBytesPerSec + disk.io.writeBytesPerSec
                    let active = total >= IOMetrics.idleDeadzoneBytesPerSec
                    // Log scale across 100 KB/s (1e5) ... 4 GB/s (4e9) -> 0.08 ... 1.0
                    let logFill: Double = active ? min(1.0, max(0.08, (log10(total) - 5.0) / 4.6)) : 0
                    let fillWidth = geo.size.width * logFill
                    let rShare = active ? (disk.io.readBytesPerSec / total) : 0
                    let wShare = active ? (disk.io.writeBytesPerSec / total) : 0
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.10))
                        HStack(spacing: 0) {
                            Rectangle().fill(Color.accentColor).frame(width: fillWidth * rShare)
                            Rectangle().fill(Color.accentColor.opacity(0.42)).frame(width: fillWidth * wShare)
                        }
                        .clipShape(Capsule())
                    }
                }
                .frame(height: 3.5)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.04))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(Color.primary.opacity(0.07), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            // 7. Temperature Curve + Deduplicated SMART 4-Grid (or Graceful Non-SMART Note)
            if let smart = disk.smart {
                if smart.temperatureCelsius != nil || !samples.isEmpty {
                    TempChartView(
                        disk: disk,
                        samples: samples,
                        selectedRange: selectedRange,
                        onRangeChanged: onRangeChanged,
                        settings: settings
                    )
                }

                HStack(spacing: 6) {
                    smartMetricTile(
                        title: "通电时长",
                        value: "\(smart.powerOnHours)h",
                        tooltip: String(format: "约 %.1f 天", Double(smart.powerOnHours) / 24.0)
                    )
                    smartMetricTile(
                        title: "剩余寿命",
                        value: "\(smart.healthPercent)%",
                        tooltip: "已磨损 \(smart.percentageUsed)%"
                    )
                    smartMetricTile(
                        title: "累计写入",
                        value: String(format: "%.1f TB", smart.tbwTerabytes),
                        tooltip: String(format: "累计读取 %.1f TB", smart.totalBytesRead / 1e12)
                    )
                    smartMetricTile(
                        title: "备用块",
                        value: "\(smart.availableSpare)%",
                        valueColor: smart.hasCriticalSmartAlert ? .red : .primary,
                        tooltip: "通电 \(smart.powerCycles) 次 · 0E 介质错误 \(smart.mediaErrors)"
                    )
                }
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 11))
                    Text("当前接口暂不支持原生 SMART · 仅展示空间与实时读写")
                        .font(.system(size: 11))
                }
                .foregroundStyle(.secondary)
                .padding(.top, 2)
            }
        }
        .padding(12)
        .background(cardBackground)
        .overlay(alignment: .leading) {
            if hasCardCriticalAlert {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color.red)
                    .frame(width: 3)
                    .padding(.vertical, 6)
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(hasCardCriticalAlert ? Color.red.opacity(0.45) : Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.08), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onHover { isHoveringCard = $0 }
        .contextMenu {
            if disk.primaryMountURL != nil {
                Button("在访达中打开") { onOpenInFinder() }
            }
            Button("复制此盘 SMART 诊断报告") { onCopySmartReport() }
        }
    }

    private var donutAccentColor: Color {
        let used = disk.space.usedFraction(alignWithFinder: settings.alignSpaceWithFinder)
        if used > 0.92 { return .red }
        if used > 0.85 { return .orange }
        return .accentColor
    }

    private func purgeableSubRow(label: String) -> some View {
        HStack {
            HStack(spacing: 5) {
                Circle()
                    .fill(donutAccentColor.opacity(0.28))
                    .frame(width: 6, height: 6)
                Text(label)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .padding(.leading, 10)
            Spacer()
            Text(ByteFormatter.formatCapacity(disk.space.purgeableBytes, binary: settings.useBinaryUnits))
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .help("macOS 会在需要空间时自动释放本地快照与缓存，Finder 已将其计入可用空间")
    }

    private func spaceLegendRow(dotColor: Color, label: String, value: String, isBold: Bool) -> some View {
        HStack {
            HStack(spacing: 6) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 7, height: 7)
                Text(label)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(value)
                .font(.system(size: 12, weight: isBold ? .semibold : .medium))
                .monospacedDigit()
                .foregroundStyle(.primary)
        }
    }

    private func smartMetricTile(title: String, value: String, valueColor: Color = .primary, tooltip: String) -> some View {
        VStack(spacing: 2) {
            Text(title)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(value)
                .font(.system(size: 12, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(valueColor)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .padding(.horizontal, 4)
        .background(Color.primary.opacity(0.04))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Color.primary.opacity(0.07), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .help(tooltip)
    }
}

/// 64x64pt 3-segment Finder-aligned space donut chart (57pt circle + 7pt stroke + 3.5pt padding = exact 64pt, zero clipping).
private struct SpaceDonutView: View {
    let space: SpaceMetrics
    let alignWithFinder: Bool

    private var usedFraction: Double {
        space.usedFraction(alignWithFinder: alignWithFinder)
    }

    private var purgeableFraction: Double {
        alignWithFinder ? space.purgeableFraction() : 0
    }

    private var accentColor: Color {
        if usedFraction > 0.92 { return .red }
        if usedFraction > 0.85 { return .orange }
        return .accentColor
    }

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.primary.opacity(0.11), lineWidth: 7)

            Circle()
                .trim(from: 0, to: CGFloat(usedFraction))
                .stroke(accentColor, style: StrokeStyle(lineWidth: 7, lineCap: .butt))
                .rotationEffect(.degrees(-90))

            if purgeableFraction > 0.008 {
                let start = min(1.0, usedFraction + 0.005)
                let end = min(1.0, usedFraction + purgeableFraction)
                if end > start {
                    Circle()
                        .trim(from: CGFloat(start), to: CGFloat(end))
                        .stroke(accentColor.opacity(0.26), style: StrokeStyle(lineWidth: 7, lineCap: .butt))
                        .rotationEffect(.degrees(-90))
                }
            }

            VStack(spacing: 0) {
                Text("\(Int(round(usedFraction * 100)))%")
                    .font(.system(size: 13, weight: .bold))
                    .monospacedDigit()
                Text("已用")
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 57, height: 57)
        .padding(3.5)
    }
}
