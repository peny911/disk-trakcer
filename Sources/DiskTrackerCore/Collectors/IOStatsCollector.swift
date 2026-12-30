import Foundation
import IOKit

/// Samples physical-disk-level read/write bytes and IOPS from `IOBlockStorageDriver.Statistics`.
/// Uses monotonic uptime nanoseconds for accurate delta timing, resets baseline cleanly after sleep/replug to prevent spikes,
/// and applies light EMA smoothing (`alpha = 0.55`) for jitter-free menu bar display.
public final class IOStatsCollector: @unchecked Sendable {

    public struct RawCounters: Equatable, Sendable {
        public let readBytes: UInt64
        public let writeBytes: UInt64
        public let readOps: UInt64
        public let writeOps: UInt64
        public let uptimeNanos: UInt64

        public init(readBytes: UInt64, writeBytes: UInt64, readOps: UInt64, writeOps: UInt64, uptimeNanos: UInt64) {
            self.readBytes = readBytes
            self.writeBytes = writeBytes
            self.readOps = readOps
            self.writeOps = writeOps
            self.uptimeNanos = uptimeNanos
        }
    }

    private struct DiskIOState {
        var previous: RawCounters
        var smoothedRead: Double
        var smoothedWrite: Double
    }

    private var states: [String: DiskIOState] = [:]
    private let lock = NSLock()
    private let emaAlpha: Double = 0.55

    public init() {}

    /// Resets all baselines (e.g., on system wake from sleep) so the next sample establishes a clean baseline with 0 speed.
    public func resetAllBaselines() {
        lock.lock()
        states.removeAll()
        lock.unlock()
    }

    public func removeBaseline(for diskID: String) {
        lock.lock()
        states.removeValue(forKey: diskID)
        lock.unlock()
    }

    /// Reads current counters from an `IOBlockStorageDriver` registry ID and computes live + EMA throughput.
    public func sample(diskID: String, driverRegistryID: UInt64) -> IOMetrics {
        guard let counters = readRawCounters(driverRegistryID: driverRegistryID) else {
            return .zero
        }
        return computeMetrics(diskID: diskID, current: counters)
    }

    /// Pure calculation core (directly unit-testable for spike/wrap/wake safety).
    public func computeMetrics(diskID: String, current: RawCounters) -> IOMetrics {
        lock.lock()
        defer { lock.unlock() }
        guard var prevState = states[diskID] else {
            states[diskID] = DiskIOState(previous: current, smoothedRead: 0, smoothedWrite: 0)
            return .zero
        }

        let prev = prevState.previous
        // Guard against clock backwards or sub-200ms timer jitter
        guard current.uptimeNanos > prev.uptimeNanos else {
            prevState.previous = current
            states[diskID] = prevState
            return .zero
        }

        let dt = Double(current.uptimeNanos - prev.uptimeNanos) / 1_000_000_000.0
        guard dt >= 0.2 else {
            return IOMetrics(
                readBytesPerSec: prevState.smoothedRead,
                writeBytesPerSec: prevState.smoothedWrite,
                smoothedReadBytesPerSec: prevState.smoothedRead,
                smoothedWriteBytesPerSec: prevState.smoothedWrite
            )
        }

        // Guard against counter reset after hotplug/driver rebuild (curr < prev)
        guard current.readBytes >= prev.readBytes,
              current.writeBytes >= prev.writeBytes,
              current.readOps >= prev.readOps,
              current.writeOps >= prev.writeOps else {
            states[diskID] = DiskIOState(previous: current, smoothedRead: 0, smoothedWrite: 0)
            return .zero
        }

        let rawRead = Double(current.readBytes - prev.readBytes) / dt
        let rawWrite = Double(current.writeBytes - prev.writeBytes) / dt
        let rawReadOps = Double(current.readOps - prev.readOps) / dt
        let rawWriteOps = Double(current.writeOps - prev.writeOps) / dt

        // Sanity cap against impossible spikes (> 30 GB/s on consumer bus indicates counter glitch)
        let maxPlausibleBytesPerSec: Double = 30_000_000_000.0
        let safeRead = rawRead <= maxPlausibleBytesPerSec ? rawRead : 0
        let safeWrite = rawWrite <= maxPlausibleBytesPerSec ? rawWrite : 0

        let smoothedR = prevState.smoothedRead * (1.0 - emaAlpha) + safeRead * emaAlpha
        let smoothedW = prevState.smoothedWrite * (1.0 - emaAlpha) + safeWrite * emaAlpha

        prevState.previous = current
        prevState.smoothedRead = smoothedR
        prevState.smoothedWrite = smoothedW
        states[diskID] = prevState

        return IOMetrics(
            readBytesPerSec: safeRead,
            writeBytesPerSec: safeWrite,
            readIOPS: rawReadOps,
            writeIOPS: rawWriteOps,
            smoothedReadBytesPerSec: smoothedR,
            smoothedWriteBytesPerSec: smoothedW
        )
    }

    private func readRawCounters(driverRegistryID: UInt64) -> RawCounters? {
        guard let matching = IORegistryEntryIDMatching(driverRegistryID) else { return nil }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }

        guard let cf = IORegistryEntryCreateCFProperty(service, "Statistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue(),
              let stats = cf as? [String: Any] else {
            return nil
        }

        let readBytes = (stats["Bytes (Read)"] as? NSNumber)?.uint64Value ?? 0
        let writeBytes = (stats["Bytes (Write)"] as? NSNumber)?.uint64Value ?? 0
        let readOps = (stats["Operations (Read)"] as? NSNumber)?.uint64Value ?? 0
        let writeOps = (stats["Operations (Write)"] as? NSNumber)?.uint64Value ?? 0
        let now = DispatchTime.now().uptimeNanoseconds

        return RawCounters(
            readBytes: readBytes,
            writeBytes: writeBytes,
            readOps: readOps,
            writeOps: writeOps,
            uptimeNanos: now
        )
    }
}
