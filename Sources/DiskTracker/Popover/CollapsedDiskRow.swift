import SwiftUI
import DiskTrackerCore

/// 46pt compact accordion summary row for non-focused disks,
/// with Apple HIG elevation, inline 2-step Eject confirmation, and eject error feedback.
public struct CollapsedDiskRow: View {
    @Environment(\.colorScheme) private var colorScheme

    public let disk: PhysicalDisk
    public let settings: AppSettings
    public let isEjecting: Bool
    public let ejectError: String?
    public let isConfirmingEject: Bool

    public let onExpand: () -> Void
    public let onRequestEject: () -> Void
    public let onConfirmEject: () -> Void
    public let onCancelEject: () -> Void
    public let onDismissEjectError: () -> Void

    @ViewState private var isHovered = false

    private var isTempAlert: Bool {
        guard let temp = disk.smart?.temperatureCelsius else { return false }
        let (_, alert) = settings.tempThresholds(for: disk)
        return temp >= alert
    }

    private var isTempWarm: Bool {
        guard let temp = disk.smart?.temperatureCelsius else { return false }
        let (warn, alert) = settings.tempThresholds(for: disk)
        return temp >= warn && temp < alert
    }

    private var hasCriticalAlert: Bool {
        (disk.smart?.hasCriticalSmartAlert ?? false) || isTempAlert
    }

    private var rowBackground: Color {
        if colorScheme == .dark {
            return Color.white.opacity(isHovered ? 0.10 : 0.055)
        } else {
            return Color.white.opacity(isHovered ? 0.84 : 0.58)
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: disk.isInternal ? "internaldrive.fill" : "externaldrive.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .background(Color.primary.opacity(0.05))
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(disk.displayName)
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1)
                        if disk.smart?.hasCriticalSmartAlert == true {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(.red)
                        }
                        Spacer()
                        if let tempC = disk.smart?.temperatureCelsius {
                            Text(ByteFormatter.formatTemperature(tempC, useFahrenheit: settings.useFahrenheit))
                                .font(.system(size: 12, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(isTempAlert ? .red : (isTempWarm ? .orange : .primary))
                        } else {
                            Text("无SMART")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        }
                    }

                    HStack(spacing: 8) {
                        let used = disk.space.usedFraction(alignWithFinder: settings.alignSpaceWithFinder)
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.primary.opacity(0.11))
                                Capsule()
                                    .fill(used > 0.92 ? Color.red : (used > 0.85 ? Color.orange : Color.accentColor))
                                    .frame(width: max(3, geo.size.width * used))
                            }
                        }
                        .frame(width: 56, height: 5)

                        let avail = ByteFormatter.formatCapacity(
                            disk.space.availableBytes(alignWithFinder: settings.alignSpaceWithFinder),
                            binary: settings.useBinaryUnits
                        )
                        Text("可用 \(avail)")
                            .font(.system(size: 11))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                if disk.isExternal {
                    Button {
                        onRequestEject()
                    } label: {
                        if isEjecting {
                            ProgressView().controlSize(.mini).frame(width: 12, height: 12)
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
            }

            if isConfirmingEject {
                HStack(spacing: 8) {
                    Text("确认推出「\(disk.displayName)」？")
                        .font(.system(size: 11))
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
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.primary.opacity(0.04))
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            }

            if let err = ejectError {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(.orange)
                        .font(.system(size: 11))
                    Text(err)
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                    Spacer()
                    Button("忽略") { onDismissEjectError() }
                        .font(.system(size: 10.5))
                        .buttonStyle(.plain)
                        .foregroundStyle(.orange)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.orange.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(rowBackground)
        .overlay(alignment: .leading) {
            if hasCriticalAlert {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color.red)
                    .frame(width: 3)
                    .padding(.vertical, 4)
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(hasCriticalAlert ? Color.red.opacity(0.45) : Color.primary.opacity(colorScheme == .dark ? 0.09 : 0.07), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture { onExpand() }
        .onHover { isHovered = $0 }
    }
}
