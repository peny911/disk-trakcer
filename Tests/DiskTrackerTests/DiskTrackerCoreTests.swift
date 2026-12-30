import Foundation
import Testing
@testable import DiskTrackerCore

@Suite("DiskTrackerCore Verification Suite")
struct DiskTrackerCoreTests {

    @Test("APFS Finder-aligned closed-form space math")
    func apfsFinderClosedFormMath() {
        let space = SpaceMetrics(
            totalBytes: 1_000_000_000_000,
            finderAvailableBytes: 388_000_000_000,
            trueFreeBytes: 318_000_000_000,
            isAPFS: true
        )
        #expect(space.actualUsedBytes == 612_000_000_000)
        #expect(space.purgeableBytes == 70_000_000_000)
        #expect(space.actualUsedBytes + space.purgeableBytes + space.trueFreeBytes == space.totalBytes)
        #expect(abs(space.usedFraction(alignWithFinder: true) - 0.612) < 0.0001)
        #expect(abs(space.usedFraction(alignWithFinder: false) - 0.682) < 0.0001)
        #expect(space.availableBytes(alignWithFinder: true) == 388_000_000_000)
        #expect(space.availableBytes(alignWithFinder: false) == 318_000_000_000)
    }

    @Test("NVMe SMART health underflow clamp, 512,000B TBW & 0E critical alert")
    func nvmeSmartCalculationsAndCriticalAlerts() {
        let worn = SmartMetrics(
            channel: .nvme,
            temperatureCelsius: 45,
            criticalWarning: 0,
            availableSpare: 100,
            availableSpareThreshold: 10,
            percentageUsed: 112,
            dataUnitsRead: 10_000,
            dataUnitsWritten: 20_000_000,
            powerCycles: 120,
            powerOnHours: 1000,
            unsafeShutdowns: 2,
            mediaErrors: 0,
            errorInfoLogEntries: 0
        )
        #expect(worn.healthPercent == 0)
        #expect(abs(worn.tbwTerabytes - 10.24) < 0.001)
        #expect(!worn.hasCriticalSmartAlert)

        // Updating temperature preserves cached lifetime counters
        let updated = worn.updatingTemperature(51)
        #expect(updated.temperatureCelsius == 51)
        #expect(updated.powerOnHours == 1000)
        #expect(updated.dataUnitsWritten == 20_000_000)

        let mediaErrDrive = SmartMetrics(
            channel: .nvme,
            temperatureCelsius: 40,
            criticalWarning: 0,
            availableSpare: 100,
            availableSpareThreshold: 10,
            percentageUsed: 1,
            dataUnitsRead: 100,
            dataUnitsWritten: 100,
            powerCycles: 10,
            powerOnHours: 50,
            unsafeShutdowns: 0,
            mediaErrors: 2,
            errorInfoLogEntries: 2
        )
        #expect(mediaErrDrive.healthPercent == 99)
        #expect(mediaErrDrive.hasCriticalSmartAlert)
    }

    @Test("IO counter reset protection & idle deadzone")
    func ioStatsSpikeAndResetGuard() {
        let collector = IOStatsCollector()
        let t0: UInt64 = 10_000_000_000
        let t1: UInt64 = 11_000_000_000
        let t2: UInt64 = 12_000_000_000

        let m0 = collector.computeMetrics(diskID: "d1", current: .init(readBytes: 1_000_000, writeBytes: 500_000, readOps: 10, writeOps: 5, uptimeNanos: t0))
        #expect(m0.readBytesPerSec == 0)

        let m1 = collector.computeMetrics(diskID: "d1", current: .init(readBytes: 101_000_000, writeBytes: 500_000, readOps: 110, writeOps: 5, uptimeNanos: t1))
        #expect(abs(m1.readBytesPerSec - 100_000_000) < 1.0)
        #expect(m1.smoothedReadBytesPerSec > 50_000_000)

        let m2 = collector.computeMetrics(diskID: "d1", current: .init(readBytes: 10_000, writeBytes: 5_000, readOps: 1, writeOps: 1, uptimeNanos: t2))
        #expect(m2.readBytesPerSec == 0)
        #expect(m2.writeBytesPerSec == 0)

        #expect(ByteFormatter.formatMenuBarSpeed(45_000).isIdle)
        #expect(ByteFormatter.formatMenuBarSpeed(45_000).text == "0K")
        #expect(!ByteFormatter.formatMenuBarSpeed(418_000_000).isIdle)
        #expect(ByteFormatter.formatMenuBarSpeed(418_000_000).text == "418M")
    }

    @Test("Temperature history sleep gap segmentation and atomic persistence")
    func tempHistorySleepGapAndPersistence() {
        let tmpFile = FileManager.default.temporaryDirectory.appendingPathComponent("dt_test_\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmpFile) }

        let store = TempHistoryStore(storageURL: tmpFile)
        let now = Date()
        let beforeSleep = now.addingTimeInterval(-3 * 3600)
        store.record(diskID: "diskA", celsius: 42, at: beforeSleep, expectedInterval: 5)
        store.record(diskID: "diskA", celsius: 43, at: beforeSleep.addingTimeInterval(65), expectedInterval: 5)

        let afterWake = now.addingTimeInterval(-300)
        store.record(diskID: "diskA", celsius: 34, at: afterWake, expectedInterval: 5)
        store.record(diskID: "diskA", celsius: 36, at: now, expectedInterval: 5)

        let samples = store.samples(for: "diskA", range: .h24, now: now)
        #expect(samples.count == 4)
        #expect(samples[0].segmentID == samples[1].segmentID)
        #expect(samples[2].segmentID > samples[1].segmentID)

        store.saveToDisk(synchronous: true)
        let reloaded = TempHistoryStore(storageURL: tmpFile)
        let reloadedSamples = reloaded.samples(for: "diskA", range: .h24, now: now)
        #expect(reloadedSamples.count == 4)
    }

    @Test("Alert hysteresis reset, 30m cooldown, low space & immediate 0E firing")
    func alertFullLifecycle() {
        let engine = AlertEngine(deliverSystemNotifications: false)
        var settings = AppSettings()
        settings.internalAlertTempC = 65
        settings.lowSpacePercentThreshold = 10

        func makeDisk(temp: Int, mediaErr: UInt64 = 0, availGB: Int64 = 200) -> PhysicalDisk {
            PhysicalDisk(
                id: "SN12345678",
                bsdName: "disk0",
                displayName: "Macintosh HD",
                modelName: "Apple SSD",
                serialNumber: "SN12345678",
                firmwareRevision: "1.0",
                interfaceDescription: "Apple NVMe",
                isInternal: true,
                isBootDisk: true,
                isRotational: false,
                isTimeMachine: false,
                isVirtual: false,
                primaryMountURL: URL(fileURLWithPath: "/"),
                smartChannel: .nvme,
                space: SpaceMetrics(totalBytes: 500_000_000_000, finderAvailableBytes: availGB * 1_000_000_000, trueFreeBytes: availGB * 1_000_000_000, isAPFS: true),
                smart: SmartMetrics(channel: .nvme, temperatureCelsius: temp, criticalWarning: 0, availableSpare: 100, availableSpareThreshold: 10, percentageUsed: 2, dataUnitsRead: 0, dataUnitsWritten: 0, powerCycles: 1, powerOnHours: 10, unsafeShutdowns: 0, mediaErrors: mediaErr, errorInfoLogEntries: 0)
            )
        }

        let t0 = Date()
        #expect(engine.evaluate(disks: [makeDisk(temp: 66)], settings: settings, now: t0).isEmpty)
        #expect(engine.evaluate(disks: [makeDisk(temp: 66)], settings: settings, now: t0.addingTimeInterval(20)).isEmpty)
        let ev1 = engine.evaluate(disks: [makeDisk(temp: 66)], settings: settings, now: t0.addingTimeInterval(35))
        #expect(ev1.count == 1)

        // Fluctuating above 60°C stays latched
        #expect(engine.evaluate(disks: [makeDisk(temp: 64)], settings: settings, now: t0.addingTimeInterval(40)).isEmpty)
        #expect(engine.evaluate(disks: [makeDisk(temp: 66)], settings: settings, now: t0.addingTimeInterval(80)).isEmpty)

        // Cool below 60°C (65 - 5 hysteresis) and pass 30m cooldown -> can fire again after 30s overheat
        #expect(engine.evaluate(disks: [makeDisk(temp: 58)], settings: settings, now: t0.addingTimeInterval(120)).isEmpty)
        let tAfterCooldown = t0.addingTimeInterval(35 * 60)
        #expect(engine.evaluate(disks: [makeDisk(temp: 67)], settings: settings, now: tAfterCooldown).isEmpty)
        let ev2 = engine.evaluate(disks: [makeDisk(temp: 67)], settings: settings, now: tAfterCooldown.addingTimeInterval(35))
        #expect(ev2.count == 1)

        // Immediate 0E + Low space in the same cycle both emit
        let evMulti = engine.evaluate(disks: [makeDisk(temp: 40, mediaErr: 1, availGB: 30)], settings: settings, now: tAfterCooldown.addingTimeInterval(40))
        #expect(evMulti.count == 2)
    }

    @Test("Notch width calculation, Fahrenheit 3-digit allowance & dual-disk disable rules")
    func notchWidthFahrenheitAndDualDiskReconciliation() {
        var settings = AppSettings()
        let defaultW = settings.estimatedMenuBarWidth(monitoredCount: 1, monitoredSmartCount: 1, hasCriticalAlert: false)
        #expect(defaultW == 58)
        #expect(AppSettings.notchTier(forWidth: defaultW) == .optimal)

        // Fahrenheit expands single temperature slot from 26pt -> 32pt (+6pt) so "149°" never clips
        settings.useFahrenheit = true
        let fahrW = settings.estimatedMenuBarWidth(monitoredCount: 1, monitoredSmartCount: 1, hasCriticalAlert: false)
        #expect(fahrW == 64)
        settings.useFahrenheit = false

        // Dual preset blocked when < 2 monitored disks
        settings.applyPreset(.dual, monitoredCount: 1, monitoredSmartCount: 1)
        #expect(settings.preset != .dual)

        // Dual preset succeeds with 2 monitored SMART disks
        settings.applyPreset(.dual, monitoredCount: 2, monitoredSmartCount: 2)
        #expect(settings.preset == .dual)
        #expect(settings.spaceStyle == .dualBar)
        #expect(settings.tempMode == .dual)

        // Unplugging 2nd disk (online monitoredCount drops to 1) dynamically shrinks width to single-disk without losing saved dual preference
        let offlineFallbackW = settings.estimatedMenuBarWidth(monitoredCount: 1, monitoredSmartCount: 1, hasCriticalAlert: false)
        #expect(offlineFallbackW == 110) // 8 + 16 + 8 + 26 + 8 + 44
        #expect(settings.spaceStyle == .dualBar)

        // Manually unchecking 2nd disk reconciles dual modes cleanly back to single-disk
        settings.reconcileDualModeAfterManualSelectionChange(monitoredCount: 1, monitoredSmartCount: 1)
        #expect(settings.spaceStyle == .filled)
        #expect(settings.tempMode == .hottest)
        #expect(settings.preset != .dual)

        // 0 monitored disks -> fallback anchor icon (24pt)
        #expect(settings.estimatedMenuBarWidth(monitoredCount: 0, monitoredSmartCount: 0, hasCriticalAlert: false) == 24)
    }

    @Test("SMART report dual-mode capacity math & serial masking edge cases")
    func smartReportFormattingAndMasking() {
        #expect(SmartReportFormatter.maskSerial("S6Z1NF0WC44005T") == "S6Z****05T")
        #expect(SmartReportFormatter.maskSerial("") == "N/A")
        #expect(SmartReportFormatter.maskSerial("N/A") == "N/A")
        #expect(SmartReportFormatter.maskSerial("12345") == "****")

        let disk = PhysicalDisk(
            id: "SN12345678",
            bsdName: "disk0",
            displayName: "Macintosh HD",
            modelName: "Apple SSD",
            serialNumber: "SN12345678",
            firmwareRevision: "1.0",
            interfaceDescription: "Apple NVMe",
            isInternal: true,
            isBootDisk: true,
            isRotational: false,
            isTimeMachine: false,
            isVirtual: false,
            primaryMountURL: URL(fileURLWithPath: "/"),
            smartChannel: .nvme,
            space: SpaceMetrics(totalBytes: 1_000_000_000_000, finderAvailableBytes: 388_000_000_000, trueFreeBytes: 318_000_000_000, isAPFS: true),
            smart: nil
        )
        var strictSettings = AppSettings()
        strictSettings.alignSpaceWithFinder = false
        let report = SmartReportFormatter.formatReport(for: [disk], settings: strictSettings, maskSerialNumbers: true)
        #expect(report.contains("已用 682 GB"))
        #expect(report.contains("可用 318 GB"))
        #expect(!report.contains("SN12345678"))
        #expect(report.contains("SN1****678"))
    }

    @Test("SemVer comparison & SHA-256 checksum helper")
    func semVerAndSha256() throws {
        let v100 = try #require(SemVer(parsing: "v1.0.0"))
        let v101 = try #require(SemVer(parsing: "1.0.1"))
        let v110 = try #require(SemVer(parsing: "v1.1.0-beta.1"))
        let v200 = try #require(SemVer(parsing: "2.0"))

        #expect(v100 < v101)
        #expect(v101 < v110)
        #expect(v110 < v200)
        #expect(!(v100 < v100))

        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("dt_sha_\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try Data("disktracker".utf8).write(to: tmp)
        let hash = try UpdateChecker.sha256Hex(of: tmp)
        #expect(hash.count == 64)
    }

    @Test("Real macOS hardware discovery and native NVMe SMART read")
    func realHardwareDiskDiscoveryAndSmartRead() {
        let topology = DiskTopologyCollector()
        let smart = SmartCollector()
        let entries = topology.discoverDisks(includeVirtual: false)

        #expect(!entries.isEmpty)
        for entry in entries {
            let d = entry.disk
            #expect(!d.isVirtual)
            #expect(d.space.totalBytes > 0)
            if let sid = entry.smartServiceRegistryID, d.smartChannel.isSupported {
                let reading = smart.readSmart(
                    serviceRegistryID: sid,
                    channel: d.smartChannel,
                    isRotational: d.isRotational,
                    hasRecentIOActivity: true,
                    forceRead: true
                )
                #expect(reading != nil)
                if let r = reading, let temp = r.temperatureCelsius {
                    #expect(temp > 5 && temp < 110)
                    print("[REAL HARDWARE] \(d.displayName) (\(d.bsdName)) | \(d.interfaceDescription) | Temp: \(temp)°C | Health: \(r.healthPercent)% | POH: \(r.powerOnHours)h | TBW: \(String(format: "%.2f", r.tbwTerabytes)) TB | Spare: \(r.availableSpare)% | 0E: \(r.mediaErrors) | Used: \(ByteFormatter.formatCapacity(d.space.actualUsedBytes)) | Avail: \(ByteFormatter.formatCapacity(d.space.finderAvailableBytes))")
                }
            }
        }
    }
}
