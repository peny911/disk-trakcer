import Foundation

/// Generates clean Markdown/plain-text SMART diagnostic reports with optional serial number masking.
public enum SmartReportFormatter {

    private static let reportDateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return df
    }()

    public static func maskSerial(_ serial: String) -> String {
        let trimmed = serial.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "N/A" else {
            return "N/A"
        }
        guard trimmed.count > 6 else {
            return "****"
        }
        let head = trimmed.prefix(3)
        let tail = trimmed.suffix(3)
        return "\(head)****\(tail)"
    }

    public static func formatReport(
        for disks: [PhysicalDisk],
        settings: AppSettings,
        maskSerialNumbers: Bool = true,
        generatedAt: Date = Date()
    ) -> String {
        var lines: [String] = [
            "# DiskTracker SMART 诊断报告",
            "生成时间：\(reportDateFormatter.string(from: generatedAt))",
            "容量口径：\(settings.alignSpaceWithFinder ? "对齐 macOS Finder" : "严格物理剩余") · \(settings.useBinaryUnits ? "二进制 1024" : "十进制 1000")",
            ""
        ]

        for disk in disks {
            let serialDisplay = maskSerialNumbers ? maskSerial(disk.serialNumber) : disk.serialNumber
            let totalStr = ByteFormatter.formatCapacity(disk.space.totalBytes, binary: settings.useBinaryUnits)
            let usedBytes = settings.alignSpaceWithFinder ? disk.space.actualUsedBytes : disk.space.strictOccupiedBytes
            let usedStr = ByteFormatter.formatCapacity(usedBytes, binary: settings.useBinaryUnits)
            let availStr = ByteFormatter.formatCapacity(
                disk.space.availableBytes(alignWithFinder: settings.alignSpaceWithFinder),
                binary: settings.useBinaryUnits
            )
            let purgeNote: String
            if disk.space.purgeableBytes > 0 {
                let pStr = ByteFormatter.formatCapacity(disk.space.purgeableBytes, binary: settings.useBinaryUnits)
                purgeNote = settings.alignSpaceWithFinder ? "（含可清除 \(pStr)）" : "（其中可清除 \(pStr) 已计入已用）"
            } else {
                purgeNote = ""
            }

            lines.append("## \(disk.displayName) (\(disk.bsdName))")
            lines.append("- 型号：\(disk.modelName)")
            lines.append("- 接口：\(disk.interfaceDescription) · \(disk.isInternal ? "内置" : "外置")")
            lines.append("- 序列号：\(serialDisplay)\(disk.firmwareRevision.isEmpty ? "" : " · 固件：\(disk.firmwareRevision)")")
            lines.append("- 空间：总计 \(totalStr) | 已用 \(usedStr) | 可用 \(availStr)\(purgeNote)")

            if let smart = disk.smart {
                let tempStr: String
                if let tempC = smart.temperatureCelsius {
                    tempStr = ByteFormatter.formatTemperature(tempC, useFahrenheit: settings.useFahrenheit)
                } else {
                    tempStr = "无传感器"
                }
                let days = String(format: "%.1f", Double(smart.powerOnHours) / 24.0)
                lines.append("- SMART 通道：\(smart.channel.rawValue)")
                lines.append("- 当前温度：\(tempStr)")
                lines.append("- 剩余寿命（健康度）：\(smart.healthPercent)%（已磨损 \(smart.percentageUsed)%）")
                lines.append("- 通电时长：\(smart.powerOnHours) 小时（约 \(days) 天） · 通电次数：\(smart.powerCycles) 次")
                lines.append("- 累计写入（TBW）：\(String(format: "%.2f TB", smart.tbwTerabytes))")
                lines.append("- 可用备用块：\(smart.availableSpare)%（警戒线 \(smart.availableSpareThreshold)%）")
                lines.append("- 介质错误 (0E)：\(smart.mediaErrors) · Critical Warning：0x\(String(smart.criticalWarning, radix: 16).uppercased())")
                if smart.hasCriticalSmartAlert {
                    lines.append("- ⚠️ 状态：检测到高危 SMART 异常，请立即备份数据！")
                } else {
                    lines.append("- 状态：正常")
                }
            } else {
                lines.append("- SMART 通道：\(disk.smartChannel.rawValue)（当前接口不支持原生 SMART 读取）")
            }
            lines.append("")
        }

        return lines.joined(separator: "\n")
    }
}
