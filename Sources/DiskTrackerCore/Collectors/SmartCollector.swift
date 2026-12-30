import Foundation
import IOKit
import CSmartBridge

/// Native zero-dependency SMART collector supporting Apple Silicon / PCIe NVMe (`IONVMeSMARTInterface`)
/// and native SATA (`IOATASMARTInterface`) without root privileges.
public final class SmartCollector: Sendable {

    public init() {}

    /// Reads SMART metrics for a given IOKit service registry ID.
    /// For rotational HDDs, callers should pass `allowRotationalWake = false` during idle background polling.
    public func readSmart(
        serviceRegistryID: UInt64,
        channel: SmartChannel,
        isRotational: Bool,
        hasRecentIOActivity: Bool,
        forceRead: Bool = false
    ) -> SmartMetrics? {
        guard channel.isSupported else { return nil }

        // Never wake spun-down rotational HDDs during idle background polling
        if isRotational && !hasRecentIOActivity && !forceRead {
            return nil
        }

        guard let matching = IORegistryEntryIDMatching(serviceRegistryID) else { return nil }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }

        let raw: DTRawSmartReading
        switch channel {
        case .nvme:
            raw = dt_read_nvme_smart(service)
        case .ata:
            raw = dt_read_ata_smart(service)
        case .none:
            return nil
        }

        guard raw.valid else { return nil }

        return SmartMetrics(
            channel: channel,
            temperatureCelsius: raw.hasTemperature ? Int(raw.temperatureCelsius) : nil,
            criticalWarning: raw.criticalWarning,
            availableSpare: raw.availableSpare,
            availableSpareThreshold: raw.availableSpareThreshold,
            percentageUsed: raw.percentageUsed,
            dataUnitsRead: raw.dataUnitsRead,
            dataUnitsWritten: raw.dataUnitsWritten,
            powerCycles: raw.powerCycles,
            powerOnHours: raw.powerOnHours,
            unsafeShutdowns: raw.unsafeShutdowns,
            mediaErrors: raw.mediaErrors,
            errorInfoLogEntries: raw.errorInfoLogEntries,
            updatedAt: Date()
        )
    }
}
