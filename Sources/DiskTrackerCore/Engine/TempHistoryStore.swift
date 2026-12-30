import Foundation

/// Two-tier per-disk temperature ring buffer with explicit `segmentID` sleep-gap tracking
/// and lightweight atomic persistence (< 50 KB) across app restarts.
public final class TempHistoryStore {

    private struct DiskHistoryBucket: Codable {
        var currentSegmentID: Int
        var lastTimestamp: Date?
        /// High-frequency buffer (up to 180 points for 15m view)
        var highRes: [TempSample]
        /// 1-minute downsampled buffer (up to 1440 points for 1h & 24h views)
        var minuteBuckets: [TempSample]
    }

    private var store: [String: DiskHistoryBucket] = [:]
    private let storageURL: URL
    private let ioQueue = DispatchQueue(label: "com.disktracker.history.io", qos: .utility)
    private let maxHighResCount = 180
    private let maxMinuteCount = 1440

    public init(storageURL: URL? = nil) {
        if let customURL = storageURL {
            self.storageURL = customURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            let dir = appSupport.appendingPathComponent("DiskTracker", isDirectory: true)
            self.storageURL = dir.appendingPathComponent("temp_history.json")
        }
        loadFromDisk()
    }

    /// Forces a segment break on all disks (e.g., on system wake from sleep) so charts never draw diagonal lines across sleep.
    public func markSleepGapForAll() {
        for key in store.keys {
            store[key]?.currentSegmentID += 1
        }
    }

    /// Appends a temperature reading, automatically breaking `segmentID` if time delta exceeds `3 * expectedInterval`.
    public func record(diskID: String, celsius: Int, at timestamp: Date = Date(), expectedInterval: TimeInterval = 5.0) {
        guard celsius > 0 && celsius < 130 else { return }

        var bucket = store[diskID] ?? DiskHistoryBucket(
            currentSegmentID: 1,
            lastTimestamp: nil,
            highRes: [],
            minuteBuckets: []
        )

        // Use at least 180s so normal 60s lock-screen sampling never causes false sleep-gap breaks
        let gapThreshold = max(180.0, expectedInterval * 3.0)
        if let last = bucket.lastTimestamp, timestamp.timeIntervalSince(last) > gapThreshold {
            bucket.currentSegmentID += 1
        }
        bucket.lastTimestamp = timestamp

        let segID = bucket.currentSegmentID

        // 1. Append to high-res 15m ring
        bucket.highRes.append(TempSample(timestamp: timestamp, celsius: celsius, segmentID: segID))
        if bucket.highRes.count > maxHighResCount {
            bucket.highRes.removeFirst(bucket.highRes.count - maxHighResCount)
        }

        // 2. Fold into 1-minute bucket ring (for 1h / 24h views)
        if let lastMin = bucket.minuteBuckets.last,
           lastMin.segmentID == segID,
           timestamp.timeIntervalSince(lastMin.timestamp) < 60.0 {
            let updated = TempSample(
                timestamp: lastMin.timestamp,
                celsius: celsius,
                minCelsius: min(lastMin.minCelsius, celsius),
                maxCelsius: max(lastMin.maxCelsius, celsius),
                segmentID: segID
            )
            bucket.minuteBuckets[bucket.minuteBuckets.count - 1] = updated
        } else {
            bucket.minuteBuckets.append(TempSample(timestamp: timestamp, celsius: celsius, segmentID: segID))
            if bucket.minuteBuckets.count > maxMinuteCount {
                bucket.minuteBuckets.removeFirst(bucket.minuteBuckets.count - maxMinuteCount)
            }
        }

        // Prune points older than 24h
        let cutoff24h = timestamp.addingTimeInterval(-24 * 60 * 60)
        bucket.minuteBuckets.removeAll(where: { $0.timestamp < cutoff24h })

        store[diskID] = bucket
    }

    public func samples(for diskID: String, range: TempHistoryRange, now: Date = Date()) -> [TempSample] {
        guard let bucket = store[diskID] else { return [] }
        let cutoff = now.addingTimeInterval(-range.windowSeconds)
        switch range {
        case .m15:
            let filtered = bucket.highRes.filter { $0.timestamp >= cutoff }
            return filtered.isEmpty ? bucket.minuteBuckets.filter { $0.timestamp >= cutoff } : filtered
        case .h1, .h24:
            let filtered = bucket.minuteBuckets.filter { $0.timestamp >= cutoff }
            if filtered.count <= 1 {
                return bucket.highRes.filter { $0.timestamp >= cutoff }
            }
            return filtered
        }
    }

    /// Persists 24h downsampled history asynchronously off the main thread (set `synchronous: true` on app termination).
    public func saveToDisk(synchronous: Bool = false) {
        var snapshot: [String: DiskHistoryBucket] = [:]
        for (k, v) in store {
            snapshot[k] = DiskHistoryBucket(
                currentSegmentID: v.currentSegmentID,
                lastTimestamp: v.lastTimestamp,
                highRes: Array(v.highRes.suffix(30)),
                minuteBuckets: v.minuteBuckets
            )
        }
        let immutableSnapshot = snapshot
        let targetURL = storageURL
        let writeBlock: @Sendable () -> Void = {
            let dir = targetURL.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .secondsSince1970
            if let data = try? encoder.encode(immutableSnapshot) {
                try? data.write(to: targetURL, options: [.atomic])
            }
        }
        if synchronous {
            ioQueue.sync(execute: writeBlock)
        } else {
            ioQueue.async(execute: writeBlock)
        }
    }

    private func loadFromDisk() {
        guard let data = try? Data(contentsOf: storageURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        if var decoded = try? decoder.decode([String: DiskHistoryBucket].self, from: data) {
            let cutoff = Date().addingTimeInterval(-24 * 60 * 60)
            for key in decoded.keys {
                decoded[key]?.minuteBuckets.removeAll(where: { $0.timestamp < cutoff })
                decoded[key]?.highRes.removeAll(where: { $0.timestamp < Date().addingTimeInterval(-15 * 60) })
                // Always increment segmentID on launch so offline gap is preserved
                decoded[key]?.currentSegmentID += 1
            }
            self.store = decoded
        }
    }
}
