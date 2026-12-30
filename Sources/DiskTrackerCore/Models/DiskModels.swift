import Foundation

public enum SmartChannel: String, Codable, Sendable {
    case nvme = "原生 NVMe"
    case ata = "原生 SATA"
    case none = "不支持原生 SMART"

    public var isSupported: Bool {
        self != .none
    }
}

public struct SpaceMetrics: Codable, Equatable, Sendable {
    public let totalBytes: Int64
    public let finderAvailableBytes: Int64
    public let trueFreeBytes: Int64
    public let isAPFS: Bool

    public init(totalBytes: Int64, finderAvailableBytes: Int64, trueFreeBytes: Int64, isAPFS: Bool) {
        self.totalBytes = max(0, totalBytes)
        self.finderAvailableBytes = max(0, min(totalBytes, finderAvailableBytes))
        self.trueFreeBytes = max(0, min(self.finderAvailableBytes, trueFreeBytes))
        self.isAPFS = isAPFS
    }

    public static let empty = SpaceMetrics(totalBytes: 0, finderAvailableBytes: 0, trueFreeBytes: 0, isAPFS: false)

    /// Actual used bytes matching macOS Finder (Total - FinderAvailable).
    public var actualUsedBytes: Int64 {
        max(0, totalBytes - finderAvailableBytes)
    }

    /// Purgeable bytes included inside FinderAvailable (FinderAvailable - TrueFree).
    public var purgeableBytes: Int64 {
        max(0, finderAvailableBytes - trueFreeBytes)
    }

    /// Strict physical occupied bytes (Total - TrueFree).
    public var strictOccupiedBytes: Int64 {
        max(0, totalBytes - trueFreeBytes)
    }

    public func usedFraction(alignWithFinder: Bool) -> Double {
        guard totalBytes > 0 else { return 0 }
        let used = alignWithFinder ? actualUsedBytes : strictOccupiedBytes
        return min(1.0, max(0.0, Double(used) / Double(totalBytes)))
    }

    public func purgeableFraction() -> Double {
        guard totalBytes > 0 else { return 0 }
        return min(1.0, max(0.0, Double(purgeableBytes) / Double(totalBytes)))
    }

    public func availableBytes(alignWithFinder: Bool) -> Int64 {
        alignWithFinder ? finderAvailableBytes : trueFreeBytes
    }
}

public struct IOMetrics: Codable, Equatable, Sendable {
    public let readBytesPerSec: Double
    public let writeBytesPerSec: Double
    public let readIOPS: Double
    public let writeIOPS: Double
    /// EMA-smoothed speeds for calm menu bar rendering
    public let smoothedReadBytesPerSec: Double
    public let smoothedWriteBytesPerSec: Double

    public static let zero = IOMetrics(
        readBytesPerSec: 0,
        writeBytesPerSec: 0,
        readIOPS: 0,
        writeIOPS: 0,
        smoothedReadBytesPerSec: 0,
        smoothedWriteBytesPerSec: 0
    )

    public init(
        readBytesPerSec: Double,
        writeBytesPerSec: Double,
        readIOPS: Double = 0,
        writeIOPS: Double = 0,
        smoothedReadBytesPerSec: Double? = nil,
        smoothedWriteBytesPerSec: Double? = nil
    ) {
        self.readBytesPerSec = max(0, readBytesPerSec)
        self.writeBytesPerSec = max(0, writeBytesPerSec)
        self.readIOPS = max(0, readIOPS)
        self.writeIOPS = max(0, writeIOPS)
        self.smoothedReadBytesPerSec = max(0, smoothedReadBytesPerSec ?? readBytesPerSec)
        self.smoothedWriteBytesPerSec = max(0, smoothedWriteBytesPerSec ?? writeBytesPerSec)
    }

    /// Idle deadzone threshold: < 100 KB/s treated as quiet in menu bar.
    public static let idleDeadzoneBytesPerSec: Double = 100_000
}

public struct SmartMetrics: Codable, Equatable, Sendable {
    public let channel: SmartChannel
    public let temperatureCelsius: Int?
    public let criticalWarning: UInt8
    public let availableSpare: UInt8
    public let availableSpareThreshold: UInt8
    public let percentageUsed: UInt8
    public let dataUnitsRead: UInt64
    public let dataUnitsWritten: UInt64
    public let powerCycles: UInt64
    public let powerOnHours: UInt64
    public let unsafeShutdowns: UInt64
    public let mediaErrors: UInt64
    public let errorInfoLogEntries: UInt64
    public let updatedAt: Date

    public init(
        channel: SmartChannel,
        temperatureCelsius: Int?,
        criticalWarning: UInt8,
        availableSpare: UInt8,
        availableSpareThreshold: UInt8,
        percentageUsed: UInt8,
        dataUnitsRead: UInt64,
        dataUnitsWritten: UInt64,
        powerCycles: UInt64,
        powerOnHours: UInt64,
        unsafeShutdowns: UInt64,
        mediaErrors: UInt64,
        errorInfoLogEntries: UInt64,
        updatedAt: Date = Date()
    ) {
        self.channel = channel
        self.temperatureCelsius = temperatureCelsius
        self.criticalWarning = criticalWarning
        self.availableSpare = availableSpare
        self.availableSpareThreshold = availableSpareThreshold
        self.percentageUsed = percentageUsed
        self.dataUnitsRead = dataUnitsRead
        self.dataUnitsWritten = dataUnitsWritten
        self.powerCycles = powerCycles
        self.powerOnHours = powerOnHours
        self.unsafeShutdowns = unsafeShutdowns
        self.mediaErrors = mediaErrors
        self.errorInfoLogEntries = errorInfoLogEntries
        self.updatedAt = updatedAt
    }

    /// Returns a copy with only the temperature updated (preserving cached lifetime SMART counters).
    public func updatingTemperature(_ newTemp: Int?, at date: Date = Date()) -> SmartMetrics {
        SmartMetrics(
            channel: channel,
            temperatureCelsius: newTemp,
            criticalWarning: criticalWarning,
            availableSpare: availableSpare,
            availableSpareThreshold: availableSpareThreshold,
            percentageUsed: percentageUsed,
            dataUnitsRead: dataUnitsRead,
            dataUnitsWritten: dataUnitsWritten,
            powerCycles: powerCycles,
            powerOnHours: powerOnHours,
            unsafeShutdowns: unsafeShutdowns,
            mediaErrors: mediaErrors,
            errorInfoLogEntries: errorInfoLogEntries,
            updatedAt: date
        )
    }

    /// Remaining life clamped safely to 0...100 (NVMe PercentageUsed can exceed 100).
    public var healthPercent: Int {
        max(0, 100 - Int(percentageUsed))
    }

    /// Per NVMe spec: 1 Data Unit = 1,000 * 512 bytes = 512,000 bytes (decimal).
    public var totalBytesWritten: Double {
        Double(dataUnitsWritten) * 512_000.0
    }

    public var totalBytesRead: Double {
        Double(dataUnitsRead) * 512_000.0
    }

    /// Decimal Terabytes Written (matching smartctl TB output).
    public var tbwTerabytes: Double {
        totalBytesWritten / 1_000_000_000_000.0
    }

    /// True if drive reports 0E Media Errors, Critical Warning flags, or low spare blocks.
    public var hasCriticalSmartAlert: Bool {
        mediaErrors > 0 ||
        criticalWarning != 0 ||
        (availableSpareThreshold > 0 && availableSpare < availableSpareThreshold)
    }
}

public struct TempSample: Codable, Equatable, Sendable {
    public let timestamp: Date
    public let celsius: Int
    public let minCelsius: Int
    public let maxCelsius: Int
    public let segmentID: Int

    public init(timestamp: Date, celsius: Int, minCelsius: Int? = nil, maxCelsius: Int? = nil, segmentID: Int) {
        self.timestamp = timestamp
        self.celsius = celsius
        self.minCelsius = minCelsius ?? celsius
        self.maxCelsius = maxCelsius ?? celsius
        self.segmentID = segmentID
    }
}

public enum TempHistoryRange: String, CaseIterable, Identifiable, Codable, Sendable {
    case m15 = "15m"
    case h1 = "1h"
    case h24 = "24h"

    public var id: String { rawValue }

    public var windowSeconds: TimeInterval {
        switch self {
        case .m15: return 15 * 60
        case .h1: return 60 * 60
        case .h24: return 24 * 60 * 60
        }
    }
}

public struct PhysicalDisk: Identifiable, Equatable, Sendable {
    /// Stable hardware identifier: Serial Number -> Volume UUID -> BSD Name
    public let id: String
    public let bsdName: String
    public let displayName: String
    public let modelName: String
    public let serialNumber: String
    public let firmwareRevision: String
    public let interfaceDescription: String
    public let isInternal: Bool
    public let isBootDisk: Bool
    public let isRotational: Bool
    public let isTimeMachine: Bool
    public let isVirtual: Bool
    public let primaryMountURL: URL?
    public let smartChannel: SmartChannel
    public var space: SpaceMetrics
    public var io: IOMetrics
    public var smart: SmartMetrics?

    public init(
        id: String,
        bsdName: String,
        displayName: String,
        modelName: String,
        serialNumber: String,
        firmwareRevision: String,
        interfaceDescription: String,
        isInternal: Bool,
        isBootDisk: Bool,
        isRotational: Bool,
        isTimeMachine: Bool,
        isVirtual: Bool,
        primaryMountURL: URL?,
        smartChannel: SmartChannel,
        space: SpaceMetrics,
        io: IOMetrics = .zero,
        smart: SmartMetrics? = nil
    ) {
        self.id = id
        self.bsdName = bsdName
        self.displayName = displayName
        self.modelName = modelName
        self.serialNumber = serialNumber
        self.firmwareRevision = firmwareRevision
        self.interfaceDescription = interfaceDescription
        self.isInternal = isInternal
        self.isBootDisk = isBootDisk
        self.isRotational = isRotational
        self.isTimeMachine = isTimeMachine
        self.isVirtual = isVirtual
        self.primaryMountURL = primaryMountURL
        self.smartChannel = smartChannel
        self.space = space
        self.io = io
        self.smart = smart
    }

    public var isExternal: Bool { !isInternal }

    /// Auto-generated default 3-character short tag for menu bar compact display.
    public var defaultShortTag: String {
        if isBootDisk || isInternal { return "INT" }
        let upper = (displayName + " " + modelName).uppercased()
        if upper.contains("990") { return "990" }
        if upper.contains("980") { return "980" }
        if upper.contains("SN850") { return "850" }
        if upper.contains("T7") { return "T7" }
        if upper.contains("T9") { return "T9" }
        let alnum = displayName.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
        let prefix = String(String.UnicodeScalarView(alnum)).prefix(3).uppercased()
        return prefix.isEmpty ? "EXT" : prefix
    }
}

public enum ByteFormatter {
    public static func formatCapacity(_ bytes: Int64, binary: Bool = false) -> String {
        let base: Double = binary ? 1024.0 : 1000.0
        let absVal = Double(max(0, bytes))
        let tb = base * base * base * base
        let gb = base * base * base
        let mb = base * base

        if absVal >= tb {
            return String(format: "%.2f %@", absVal / tb, binary ? "TiB" : "TB")
        } else if absVal >= gb {
            let v = absVal / gb
            return v >= 100 ? String(format: "%.0f %@", v, binary ? "GiB" : "GB") : String(format: "%.1f %@", v, binary ? "GiB" : "GB")
        } else if absVal >= mb {
            return String(format: "%.0f %@", absVal / mb, binary ? "MiB" : "MB")
        } else if absVal > 0 {
            return binary ? "< 1 MiB" : "< 1 MB"
        } else {
            return binary ? "0 GiB" : "0 GB"
        }
    }

    /// Compact single-unit capacity for menu bar (e.g. "388G", "1.2T").
    public static func formatCompactCapacity(_ bytes: Int64, binary: Bool = false) -> String {
        let base: Double = binary ? 1024.0 : 1000.0
        let absVal = Double(max(0, bytes))
        let tb = base * base * base * base
        let gb = base * base * base
        if absVal >= tb {
            return String(format: "%.1fT", absVal / tb)
        } else {
            return String(format: "%.0fG", absVal / gb)
        }
    }

    /// Fixed-width 4-character menu bar speed readout (e.g. "418M", "1.8G", "  0K").
    public static func formatMenuBarSpeed(_ bytesPerSec: Double) -> (text: String, isIdle: Bool) {
        if bytesPerSec < IOMetrics.idleDeadzoneBytesPerSec {
            return ("0K", true)
        }
        let kb = bytesPerSec / 1000.0
        let mb = bytesPerSec / 1_000_000.0
        let gb = bytesPerSec / 1_000_000_000.0

        if gb >= 1.0 {
            return (String(format: "%.1fG", min(9.9, gb)), false)
        } else if mb >= 1.0 {
            return (String(format: "%.0fM", min(999, mb)), false)
        } else {
            return (String(format: "%.0fK", min(999, kb)), false)
        }
    }

    public static func formatPopoverSpeed(_ bytesPerSec: Double) -> String {
        if bytesPerSec < IOMetrics.idleDeadzoneBytesPerSec {
            return "0 KB/s"
        }
        let mb = bytesPerSec / 1_000_000.0
        let gb = bytesPerSec / 1_000_000_000.0
        if gb >= 1.0 {
            return String(format: "%.2f GB/s", gb)
        } else if mb >= 1.0 {
            return mb >= 100 ? String(format: "%.0f MB/s", mb) : String(format: "%.1f MB/s", mb)
        } else {
            return String(format: "%.0f KB/s", bytesPerSec / 1000.0)
        }
    }

    public static func formatTemperature(_ celsius: Int, useFahrenheit: Bool, includeUnit: Bool = true) -> String {
        let value = useFahrenheit ? Int(round(Double(celsius) * 9.0 / 5.0 + 32.0)) : celsius
        if includeUnit {
            return "\(value)\(useFahrenheit ? "°F" : "°C")"
        }
        return "\(value)°"
    }
}
