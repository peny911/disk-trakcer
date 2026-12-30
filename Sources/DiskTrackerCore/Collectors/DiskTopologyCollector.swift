import Foundation
import IOKit
import IOKit.storage
import DiskArbitration

/// Discovers physical disks via IOKit, maps mounted APFS/ExFAT/HFS+ volumes back to physical drives,
/// filters virtual images & network volumes by default, and queries Finder-aligned capacity metrics off the main thread.
public final class DiskTopologyCollector: Sendable {

    public struct DiscoveredDiskEntry {
        public let disk: PhysicalDisk
        public let driverRegistryID: UInt64?
        public let smartServiceRegistryID: UInt64?
    }

    public init() {}

    /// Lightweight capacity-only refresh for already-discovered disks (avoids re-walking IOKit or waking sleeping HDDs).
    public func refreshSpaceOnly(for disks: [PhysicalDisk]) -> [String: SpaceMetrics] {
        let keys: Set<URLResourceKey> = [
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
            .volumeLocalizedFormatDescriptionKey
        ]
        var updated: [String: SpaceMetrics] = [:]
        for disk in disks {
            guard let url = disk.primaryMountURL,
                  let values = try? url.resourceValues(forKeys: keys) else { continue }
            let total = Int64(values.volumeTotalCapacity ?? 0)
            guard total > 0 else { continue }
            let finderAvail = values.volumeAvailableCapacityForImportantUsage ?? Int64(values.volumeAvailableCapacity ?? 0)
            let trueFree = Int64(values.volumeAvailableCapacity ?? Int(finderAvail))
            let isAPFS = (values.volumeLocalizedFormatDescription ?? "").uppercased().contains("APFS")
            updated[disk.id] = SpaceMetrics(
                totalBytes: total,
                finderAvailableBytes: finderAvail,
                trueFreeBytes: trueFree,
                isAPFS: isAPFS
            )
        }
        return updated
    }

    /// Enumerates physical disks and mounted volume space metrics. Call from a background queue.
    public func discoverDisks(includeVirtual: Bool) -> [DiscoveredDiskEntry] {
        // 1. Collect all mounted local volumes and map each to its physical whole-disk BSD name (e.g. "disk0", "disk6")
        let volumeMap = mapMountedVolumesToPhysicalBSD()

        // 2. Enumerate all Whole IOMedia services that sit directly under an IOBlockStorageDriver (physical drives)
        guard let matching = IOServiceMatching(kIOMediaClass) as NSMutableDictionary? else {
            return []
        }
        matching[kIOMediaWholeKey] = kCFBooleanTrue

        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iterator) }

        var entries: [DiscoveredDiskEntry] = []
        var seenIDs = Set<String>()

        while case let media = IOIteratorNext(iterator), media != 0 {
            defer { IOObjectRelease(media) }

            guard let bsdName = stringProperty(media, key: kIOBSDNameKey) else { continue }

            // Ensure this Whole IOMedia is backed by an IOBlockStorageDriver (skips synthesized AppleAPFSMedia containers!)
            guard let driverService = findAncestor(of: media, conformingTo: "IOBlockStorageDriver", maxDepth: 4) else {
                continue
            }
            defer { IOObjectRelease(driverService) }

            let isVirtual = detectVirtualDisk(from: media)
            if isVirtual && !includeVirtual {
                continue
            }

            // Inspect storage device characteristics & protocol characteristics up the ancestor chain
            let deviceInfo = inspectStorageCharacteristics(from: driverService)
            let smartInfo = findSmartService(from: driverService)
            defer {
                if let s = smartInfo.service { IOObjectRelease(s) }
            }

            let mediaSize = int64Property(media, key: kIOMediaSizeKey) ?? 0
            let matchedVolumes = volumeMap[bsdName] ?? []

            // Pick primary volume: prefer root filesystem ("/"), then Data volume, then largest user-visible volume
            let primaryVolume = choosePrimaryVolume(from: matchedVolumes)
            let isBoot = matchedVolumes.contains(where: { $0.isRoot })
            let isTimeMachine = matchedVolumes.contains(where: { $0.isTimeMachine })

            // Compute SpaceMetrics from the primary mounted volume (or fallback to raw physical size)
            let space: SpaceMetrics
            if let vol = primaryVolume {
                space = vol.space
            } else {
                space = SpaceMetrics(totalBytes: mediaSize, finderAvailableBytes: 0, trueFreeBytes: 0, isAPFS: false)
            }

            // Skip completely unmounted internal auxiliary media (e.g. Apple_APFS_ISC / Recovery-only partitions with 0 user volumes and < 10GB)
            if primaryVolume == nil && mediaSize < 10_000_000_000 && deviceInfo.isInternal {
                continue
            }

            let rawSerial = deviceInfo.serialNumber.trimmingCharacters(in: .whitespacesAndNewlines)
            let isReliableSerial = Self.isReliableHardwareSerial(rawSerial)
            var hardwareID: String
            if isReliableSerial {
                hardwareID = rawSerial
            } else if let volUUID = primaryVolume?.volumeUUID, !volUUID.isEmpty {
                hardwareID = "UUID-\(volUUID)"
            } else {
                hardwareID = "BSD-\(bsdName)"
            }

            // Defend against cheap dual-bay USB bridges reporting identical placeholder serials
            if seenIDs.contains(hardwareID) {
                if let volUUID = primaryVolume?.volumeUUID, !volUUID.isEmpty {
                    hardwareID = "\(hardwareID)-\(volUUID.prefix(8))"
                } else {
                    hardwareID = "\(hardwareID)-\(bsdName)"
                }
            }
            seenIDs.insert(hardwareID)

            let displayName: String
            if let volName = primaryVolume?.name, !volName.isEmpty {
                displayName = volName
            } else if !deviceInfo.productName.isEmpty {
                displayName = deviceInfo.productName
            } else {
                displayName = bsdName
            }

            let modelName = deviceInfo.productName.isEmpty ? displayName : deviceInfo.productName

            var driverID: UInt64 = 0
            IORegistryEntryGetRegistryEntryID(driverService, &driverID)

            var smartID: UInt64?
            if let s = smartInfo.service {
                var sid: UInt64 = 0
                if IORegistryEntryGetRegistryEntryID(s, &sid) == KERN_SUCCESS {
                    smartID = sid
                }
            }

            let disk = PhysicalDisk(
                id: hardwareID,
                bsdName: bsdName,
                displayName: displayName,
                modelName: modelName,
                serialNumber: rawSerial.isEmpty ? "N/A" : rawSerial,
                firmwareRevision: deviceInfo.firmwareRevision,
                interfaceDescription: deviceInfo.interfaceDescription,
                isInternal: deviceInfo.isInternal,
                isBootDisk: isBoot,
                isRotational: deviceInfo.isRotational,
                isTimeMachine: isTimeMachine,
                isVirtual: isVirtual,
                primaryMountURL: primaryVolume?.url,
                smartChannel: smartInfo.channel,
                space: space
            )

            entries.append(DiscoveredDiskEntry(
                disk: disk,
                driverRegistryID: driverID != 0 ? driverID : nil,
                smartServiceRegistryID: smartID
            ))
        }

        // Deterministic ordering: boot disk first, then internal, then external alphabetically
        return entries.sorted { a, b in
            if a.disk.isBootDisk != b.disk.isBootDisk { return a.disk.isBootDisk }
            if a.disk.isInternal != b.disk.isInternal { return a.disk.isInternal }
            return a.disk.displayName.localizedCaseInsensitiveCompare(b.disk.displayName) == .orderedAscending
        }
    }

    // MARK: - Mounted Volume Mapping

    private struct VolumeInfo {
        let url: URL
        let name: String
        let volumeUUID: String?
        let isRoot: Bool
        let isTimeMachine: Bool
        let space: SpaceMetrics
    }

    private func mapMountedVolumesToPhysicalBSD() -> [String: [VolumeInfo]] {
        let keys: [URLResourceKey] = [
            .volumeNameKey,
            .volumeUUIDStringKey,
            .volumeIsLocalKey,
            .volumeIsRootFileSystemKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
            .volumeLocalizedFormatDescriptionKey
        ]

        guard let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: keys,
            options: [.skipHiddenVolumes]
        ) else {
            return [:]
        }

        var result: [String: [VolumeInfo]] = [:]

        for url in urls {
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            // Filter out network volumes (SMB / NFS / AFP / WebDAV)
            if values.volumeIsLocal == false { continue }

            let path = url.path
            // Skip Simulator / CoreSimulator / Preboot / VM / Update helper mounts
            if path.contains("/Library/Developer/CoreSimulator") ||
               path.hasPrefix("/System/Volumes/Preboot") ||
               path.hasPrefix("/System/Volumes/VM") ||
               path.hasPrefix("/System/Volumes/Update") ||
               path.hasPrefix("/System/Volumes/Hardware") ||
               path.hasPrefix("/System/Volumes/xarts") {
                continue
            }

            guard let deviceBSD = bsdNameForMountPath(path),
                  let physicalBSD = resolvePhysicalWholeDiskBSD(from: deviceBSD) else {
                continue
            }

            let total = Int64(values.volumeTotalCapacity ?? 0)
            let finderAvail = values.volumeAvailableCapacityForImportantUsage ?? Int64(values.volumeAvailableCapacity ?? 0)
            let trueFree = Int64(values.volumeAvailableCapacity ?? Int(finderAvail))
            let formatDesc = (values.volumeLocalizedFormatDescription ?? "").uppercased()
            let isAPFS = formatDesc.contains("APFS")

            let name = values.volumeName ?? url.lastPathComponent
            let isRoot = values.volumeIsRootFileSystem ?? (path == "/")
            let isTM = name.localizedCaseInsensitiveContains("Time Machine") ||
                       name.localizedCaseInsensitiveContains("Backups of ")

            let info = VolumeInfo(
                url: url,
                name: name,
                volumeUUID: values.volumeUUIDString,
                isRoot: isRoot,
                isTimeMachine: isTM,
                space: SpaceMetrics(
                    totalBytes: total,
                    finderAvailableBytes: finderAvail,
                    trueFreeBytes: trueFree,
                    isAPFS: isAPFS
                )
            )
            result[physicalBSD, default: []].append(info)
        }

        return result
    }

    private func choosePrimaryVolume(from volumes: [VolumeInfo]) -> VolumeInfo? {
        if let root = volumes.first(where: { $0.isRoot }) { return root }
        return volumes.max(by: { $0.space.totalBytes < $1.space.totalBytes })
    }

    private func bsdNameForMountPath(_ path: String) -> String? {
        var st = statfs()
        guard statfs(path, &st) == 0 else { return nil }
        let raw = withUnsafePointer(to: &st.f_mntfromname) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) {
                String(cString: $0)
            }
        }
        guard raw.hasPrefix("/dev/") else { return nil }
        return String(raw.dropFirst(5))
    }

    /// Walks IOKit parents from a mounted volume BSD name (including APFS snapshots like `disk3s1s1` -> `disk3s1` -> `disk0`)
    /// to find the owning physical `Whole == true` `IOMedia` backed by an `IOBlockStorageDriver`.
    private func resolvePhysicalWholeDiskBSD(from bsdName: String) -> String? {
        var candidate = bsdName
        var service: io_service_t = 0

        // Handle APFS sealed snapshot BSD names like disk3s1s1 -> strip trailing sN if not directly registered
        for _ in 0..<3 {
            if let matching = IOBSDNameMatching(kIOMainPortDefault, 0, candidate) {
                service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
                if service != 0 { break }
            }
            if let lastS = candidate.lastIndex(of: "s"), lastS > candidate.startIndex {
                candidate = String(candidate[..<lastS])
            } else {
                break
            }
        }

        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }

        // BFS upward across IOKit service plane to find physical IOMedia with Whole == true AND IOBlockStorageDriver ancestor
        var queue: [io_registry_entry_t] = [service]
        IOObjectRetain(service)
        var visited = Set<UInt64>()
        var foundBSD: String?

        defer {
            for item in queue { IOObjectRelease(item) }
        }

        var idx = 0
        while idx < queue.count && idx < 64 {
            let current = queue[idx]
            idx += 1

            var entryID: UInt64 = 0
            IORegistryEntryGetRegistryEntryID(current, &entryID)
            if visited.contains(entryID) { continue }
            visited.insert(entryID)

            if IOObjectConformsTo(current, kIOMediaClass) != 0,
               boolProperty(current, key: kIOMediaWholeKey) == true,
               let wholeBSD = stringProperty(current, key: kIOBSDNameKey),
               let drv = findAncestor(of: current, conformingTo: "IOBlockStorageDriver", maxDepth: 3) {
                IOObjectRelease(drv)
                foundBSD = wholeBSD
                break
            }

            var parentIter: io_iterator_t = 0
            if IORegistryEntryGetParentIterator(current, kIOServicePlane, &parentIter) == KERN_SUCCESS {
                while case let parent = IOIteratorNext(parentIter), parent != 0 {
                    queue.append(parent)
                }
                IOObjectRelease(parentIter)
            }
        }

        return foundBSD
    }

    private static func isReliableHardwareSerial(_ serial: String) -> Bool {
        guard serial.count >= 5 else { return false }
        let upper = serial.uppercased()
        let bogusSet: Set<String> = ["000000000000", "1234567890AB", "123456789012", "FFFFFFFFFFFF", "UNKNOWN", "DEFAULT"]
        if bogusSet.contains(upper) { return false }
        if Set(upper).count <= 1 { return false } // all-zeros / all-Fs
        return true
    }

    // MARK: - Device Characteristics & SMART Node Discovery

    private struct StorageCharacteristics {
        var productName: String = ""
        var serialNumber: String = ""
        var firmwareRevision: String = ""
        var interfaceDescription: String = "Storage"
        var isInternal: Bool = false
        var isRotational: Bool = false
    }

    private func inspectStorageCharacteristics(from startNode: io_registry_entry_t) -> StorageCharacteristics {
        var info = StorageCharacteristics()
        var interconnect = ""
        var location = ""
        var mediumType = ""

        walkAncestors(from: startNode, maxDepth: 10) { node in
            if let devDict = dictProperty(node, key: "Device Characteristics") {
                if info.productName.isEmpty, let name = devDict["Product Name"] as? String {
                    info.productName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                if info.serialNumber.isEmpty, let sn = devDict["Serial Number"] as? String {
                    info.serialNumber = sn.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                if info.firmwareRevision.isEmpty, let fw = devDict["Product Revision Level"] as? String {
                    info.firmwareRevision = fw.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                if mediumType.isEmpty, let mt = devDict["Medium Type"] as? String {
                    mediumType = mt
                }
            }

            if let protoDict = dictProperty(node, key: "Protocol Characteristics") {
                if interconnect.isEmpty, let ic = protoDict["Physical Interconnect"] as? String {
                    interconnect = ic
                }
                if location.isEmpty, let loc = protoDict["Physical Interconnect Location"] as? String {
                    location = loc
                }
            }

            // Fallback USB serial / product names
            if info.serialNumber.isEmpty, let usbSN = stringProperty(node, key: "USB Serial Number") {
                info.serialNumber = usbSN.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if info.productName.isEmpty, let usbName = stringProperty(node, key: "USB Product Name") {
                info.productName = usbName.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        info.isInternal = location.localizedCaseInsensitiveContains("Internal") ||
                          interconnect.localizedCaseInsensitiveContains("Apple Fabric")
        info.isRotational = mediumType.localizedCaseInsensitiveContains("Rotational")

        if interconnect.localizedCaseInsensitiveContains("Apple Fabric") {
            info.interfaceDescription = "Apple NVMe · PCIe"
        } else if interconnect.localizedCaseInsensitiveContains("PCI-Express") {
            info.interfaceDescription = info.isInternal ? "NVMe · PCIe" : "USB4 / TB4 NVMe"
        } else if interconnect.localizedCaseInsensitiveContains("USB") {
            info.interfaceDescription = "USB 外置存储"
        } else if interconnect.localizedCaseInsensitiveContains("SATA") {
            info.interfaceDescription = "SATA"
        } else if !interconnect.isEmpty {
            info.interfaceDescription = interconnect
        }

        return info
    }

    private func findSmartService(from driverNode: io_registry_entry_t) -> (service: io_service_t?, channel: SmartChannel) {
        var matchedService: io_service_t?
        var channel: SmartChannel = .none

        walkAncestors(from: driverNode, maxDepth: 8) { node in
            guard matchedService == nil else { return }

            if boolProperty(node, key: "NVMe SMART Capable") == true {
                IOObjectRetain(node)
                matchedService = node
                channel = .nvme
                return
            }

            if IOObjectConformsTo(node, "IOATABlockStorageDevice") != 0,
               boolProperty(node, key: "SMART Capable") == true {
                IOObjectRetain(node)
                matchedService = node
                channel = .ata
                return
            }
        }

        return (matchedService, channel)
    }

    private func detectVirtualDisk(from mediaNode: io_registry_entry_t) -> Bool {
        var virtualFound = false
        walkAncestors(from: mediaNode, maxDepth: 10) { node in
            if IOObjectConformsTo(node, "IOHDIXHDDrive") != 0 ||
               IOObjectConformsTo(node, "AppleDiskImageDevice") != 0 ||
               IOObjectConformsTo(node, "AppleDiskImageController") != 0 {
                virtualFound = true
            }
            if let protoDict = dictProperty(node, key: "Protocol Characteristics"),
               let ic = protoDict["Physical Interconnect"] as? String,
               (ic.localizedCaseInsensitiveContains("Disk Image") || ic.localizedCaseInsensitiveContains("Virtual")) {
                virtualFound = true
            }
        }
        return virtualFound
    }

    // MARK: - IOKit Helpers

    private func findAncestor(of entry: io_registry_entry_t, conformingTo className: String, maxDepth: Int) -> io_registry_entry_t? {
        var found: io_registry_entry_t?
        walkAncestors(from: entry, maxDepth: maxDepth) { node in
            if found == nil && IOObjectConformsTo(node, className) != 0 {
                IOObjectRetain(node)
                found = node
            }
        }
        return found
    }

    private func walkAncestors(from start: io_registry_entry_t, maxDepth: Int, visit: (io_registry_entry_t) -> Void) {
        var currentLevel: [io_registry_entry_t] = [start]
        IOObjectRetain(start)
        var visited = Set<UInt64>()

        for _ in 0...maxDepth {
            var nextLevel: [io_registry_entry_t] = []
            for node in currentLevel {
                var eid: UInt64 = 0
                IORegistryEntryGetRegistryEntryID(node, &eid)
                if !visited.contains(eid) {
                    visited.insert(eid)
                    visit(node)

                    var parentIter: io_iterator_t = 0
                    if IORegistryEntryGetParentIterator(node, kIOServicePlane, &parentIter) == KERN_SUCCESS {
                        while case let parent = IOIteratorNext(parentIter), parent != 0 {
                            nextLevel.append(parent)
                        }
                        IOObjectRelease(parentIter)
                    }
                }
                IOObjectRelease(node)
            }
            currentLevel = nextLevel
            if currentLevel.isEmpty { break }
        }
        for leftover in currentLevel { IOObjectRelease(leftover) }
    }

    private func stringProperty(_ entry: io_registry_entry_t, key: String) -> String? {
        guard let cf = IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() else {
            return nil
        }
        return cf as? String
    }

    private func boolProperty(_ entry: io_registry_entry_t, key: String) -> Bool? {
        guard let cf = IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() else {
            return nil
        }
        return cf as? Bool
    }

    private func int64Property(_ entry: io_registry_entry_t, key: String) -> Int64? {
        guard let cf = IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() else {
            return nil
        }
        return (cf as? NSNumber)?.int64Value
    }

    private func dictProperty(_ entry: io_registry_entry_t, key: String) -> [String: Any]? {
        guard let cf = IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() else {
            return nil
        }
        return cf as? [String: Any]
    }
}
