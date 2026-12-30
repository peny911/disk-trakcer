import Foundation
import AppKit
import Observation
import ServiceManagement

/// Central reactive monitoring engine coordinating tiered IOKit polling, power/lock/visibility throttling,
/// 24h persistent temperature history, alerting, settings persistence, and safe disk ejection.
@MainActor
@Observable
public final class DiskMonitorEngine {

    public private(set) var disks: [PhysicalDisk] = []
    public private(set) var hasCompletedInitialScan: Bool = false
    public var settings: AppSettings {
        didSet {
            settingsStore.save(settings)
            handleSettingsChanged(oldValue: oldValue, newValue: settings)
        }
    }

    public private(set) var ejectErrors: [String: String] = [:]
    public private(set) var ejectingDiskIDs: Set<String> = []
    public private(set) var isPopoverOpen: Bool = false
    public private(set) var isStatusItemVisible: Bool = true
    public private(set) var historyRevision: Int = 0
    public private(set) var launchAtLoginStatus: LaunchAtLoginStatus = .disabled
    public private(set) var updateState: UpdateCheckState = .idle

    /// Callback fired whenever menu bar visual state should redraw.
    public var onMenuBarStateChanged: (() -> Void)?

    private let settingsStore: SettingsStore
    private nonisolated let topologyCollector = DiskTopologyCollector()
    private nonisolated let ioCollector = IOStatsCollector()
    private nonisolated let smartCollector = SmartCollector()
    private let ejector = DiskEjector()
    private let launchManager = LaunchAtLoginManager()
    private let updateChecker = UpdateChecker()
    public let historyStore: TempHistoryStore
    private let alertEngine: AlertEngine

    private let workerQueue = DispatchQueue(label: "com.disktracker.worker", qos: .utility)

    private var driverIDs: [String: UInt64] = [:]
    private var smartServiceIDs: [String: UInt64] = [:]
    /// Tracks critical SMART disks we already auto-focused once, so the user stays free to expand other disks.
    private var autoFocusedCriticalIDs: Set<String> = []

    private var ioTimer: DispatchSourceTimer?
    private var tempTimer: DispatchSourceTimer?
    private var spaceTimer: DispatchSourceTimer?
    private var smartTimer: DispatchSourceTimer?
    private var persistTimer: DispatchSourceTimer?
    private var updateTimer: DispatchSourceTimer?

    private var wakeTask: DispatchWorkItem?
    private var mountDebounceTask: DispatchWorkItem?

    private var isSystemAsleep = false
    private var isScreenAsleep = false
    private var isSessionLocked = false

    private var workspaceObservers: [NSObjectProtocol] = []
    private var distributedObservers: [NSObjectProtocol] = []

    public init(settingsStore: SettingsStore = SettingsStore(), historyStore: TempHistoryStore = TempHistoryStore()) {
        self.settingsStore = settingsStore
        self.historyStore = historyStore
        self.alertEngine = AlertEngine(deliverSystemNotifications: true)
        self.settings = settingsStore.load()
        self.updateChecker.onStateChanged = { [weak self] newState in
            self?.updateState = newState
        }
    }

    private var isDisplayInactive: Bool {
        isSystemAsleep || isScreenAsleep || isSessionLocked
    }

    // MARK: - Computed Views

    public var visiblePopoverDisks: [PhysicalDisk] {
        disks
            .filter { !settings.isHiddenInPopover($0) }
            .sorted { a, b in
                let aCrit = a.smart?.hasCriticalSmartAlert ?? false
                let bCrit = b.smart?.hasCriticalSmartAlert ?? false
                if aCrit != bCrit { return aCrit }
                if a.isBootDisk != b.isBootDisk { return a.isBootDisk }
                if a.isInternal != b.isInternal { return a.isInternal }
                return a.displayName.localizedCaseInsensitiveCompare(b.displayName) == .orderedAscending
            }
    }

    /// Disks explicitly checked for Menu Bar monitoring, deterministically sorted (boot -> internal -> alphabetical).
    public var monitoredMenuBarDisks: [PhysicalDisk] {
        disks
            .filter { settings.isMonitoredInMenuBar($0) }
            .sorted { a, b in
                if a.isBootDisk != b.isBootDisk { return a.isBootDisk }
                if a.isInternal != b.isInternal { return a.isInternal }
                return a.displayName.localizedCaseInsensitiveCompare(b.displayName) == .orderedAscending
            }
    }

    public var monitoredMenuBarSmartDisks: [PhysicalDisk] {
        monitoredMenuBarDisks.filter { $0.smart?.temperatureCelsius != nil }
    }

    public var hasAnyCriticalAlert: Bool {
        disks.contains { disk in
            if disk.smart?.hasCriticalSmartAlert == true { return true }
            if settings.isMonitoredInMenuBar(disk), let temp = disk.smart?.temperatureCelsius {
                let (_, alertThreshold) = settings.tempThresholds(for: disk)
                if temp >= alertThreshold { return true }
            }
            return false
        }
    }

    public var currentExpandedDiskID: String? {
        let visible = visiblePopoverDisks
        guard !visible.isEmpty else { return nil }
        if let saved = settings.lastExpandedDiskID, visible.contains(where: { $0.id == saved }) {
            return saved
        }
        return visible.first?.id
    }

    // MARK: - Lifecycle

    public func start() {
        syncLaunchAtLoginFromSystem()
        alertEngine.requestAuthorizationIfNeeded()
        registerSystemNotifications()
        refreshAllNow(forceSmart: true)
        rebuildTimers()
        if settings.autoCheckUpdates {
            Task { @MainActor [weak self] in
                guard let self else { return }
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                await self.updateChecker.checkForUpdates(settings: self.settings, manual: false)
            }
        }
    }

    public func stop() {
        wakeTask?.cancel()
        mountDebounceTask?.cancel()
        cancelAllTimers()
        historyStore.saveToDisk(synchronous: true)
        for obs in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
        for obs in distributedObservers {
            DistributedNotificationCenter.default().removeObserver(obs)
        }
        workspaceObservers.removeAll()
        distributedObservers.removeAll()
    }

    public func setPopoverOpen(_ open: Bool) {
        guard isPopoverOpen != open else { return }
        isPopoverOpen = open
        rebuildTimers()
        if open {
            refreshAllNow(forceSmart: true)
        }
    }

    public func setStatusItemVisible(_ visible: Bool) {
        guard isStatusItemVisible != visible else { return }
        isStatusItemVisible = visible
        rebuildIOTimer()
        if visible {
            onMenuBarStateChanged?()
        }
    }

    public func setExpandedDisk(_ diskID: String) {
        if settings.lastExpandedDiskID != diskID {
            settings.lastExpandedDiskID = diskID
        }
    }

    public func setDiskMonitoredInMenuBar(_ disk: PhysicalDisk, monitored: Bool) {
        var updated = settings
        var rule = updated.diskRules[disk.id] ?? MonitoredDiskRule(
            hardwareID: disk.id,
            showInMenuBar: monitored,
            shortTag: disk.defaultShortTag
        )
        rule.showInMenuBar = monitored
        updated.diskRules[disk.id] = rule

        // Use persisted monitored count (not transient offline count) so unplugging a 2nd drive doesn't wipe dual config
        let persistedTotal = updated.persistedMonitoredCount(onlineDisks: disks)
        let onlineMonSmart = disks.filter { updated.isMonitoredInMenuBar($0) && $0.smart?.temperatureCelsius != nil }.count
        let effectiveSmartCount = max(onlineMonSmart, persistedTotal >= 2 ? (updated.tempMode == .dual && !monitored ? onlineMonSmart : 2) : onlineMonSmart)

        if !monitored {
            updated.reconcileDualModeAfterManualSelectionChange(
                monitoredCount: persistedTotal,
                monitoredSmartCount: effectiveSmartCount
            )
        }
        settings = updated
    }

    public func setDiskShortTag(_ disk: PhysicalDisk, tag: String) {
        var updated = settings
        var rule = updated.diskRules[disk.id] ?? MonitoredDiskRule(
            hardwareID: disk.id,
            showInMenuBar: updated.isMonitoredInMenuBar(disk),
            shortTag: disk.defaultShortTag
        )
        rule.shortTag = String(tag.prefix(3)).uppercased()
        updated.diskRules[disk.id] = rule
        settings = updated
    }

    public func applyPreset(_ preset: TrayPreset) {
        var updated = settings
        updated.applyPreset(
            preset,
            monitoredCount: monitoredMenuBarDisks.count,
            monitoredSmartCount: monitoredMenuBarSmartDisks.count
        )
        settings = updated
    }

    public func clearEjectError(for diskID: String) {
        ejectErrors.removeValue(forKey: diskID)
    }

    public func ejectDisk(_ disk: PhysicalDisk) {
        guard disk.isExternal, !ejectingDiskIDs.contains(disk.id) else { return }
        ejectingDiskIDs.insert(disk.id)
        ejectErrors.removeValue(forKey: disk.id)

        ejector.ejectPhysicalDisk(bsdName: disk.bsdName, mountPath: disk.primaryMountURL?.path) { [weak self] result in
            guard let self else { return }
            self.ejectingDiskIDs.remove(disk.id)
            switch result {
            case .success:
                self.ejectErrors.removeValue(forKey: disk.id)
                self.refreshAllNow(forceSmart: false)
            case .busy(let processName):
                self.ejectErrors[disk.id] = "无法推出：正被 \(processName) 占用"
                self.setExpandedDisk(disk.id)
            case .failed(let message):
                self.ejectErrors[disk.id] = "推出失败：\(message)"
                self.setExpandedDisk(disk.id)
            }
        }
    }

    public func openInFinder(_ disk: PhysicalDisk) {
        if let url = disk.primaryMountURL {
            NSWorkspace.shared.open(url)
        }
    }

    public func copySmartReport(for targetDisks: [PhysicalDisk]? = nil, maskSerials: Bool = true) {
        let list = targetDisks ?? visiblePopoverDisks
        let report = SmartReportFormatter.formatReport(for: list, settings: settings, maskSerialNumbers: maskSerials)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(report, forType: .string)
    }

    // MARK: - Launch at Login & Updates

    public func openSystemLoginItemsSettings() {
        launchManager.openSystemLoginItemsSettings()
    }

    public func checkForUpdatesNow() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.updateChecker.checkForUpdates(settings: self.settings, manual: true)
        }
    }

    public func downloadUpdate(_ release: ReleaseInfo) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.updateChecker.downloadAndOpenInstaller(for: release)
        }
    }

    public func openReleasePage(_ release: ReleaseInfo) {
        updateChecker.openReleasePage(for: release)
    }

    public func ignoreUpdate(_ release: ReleaseInfo) {
        settings.ignoredUpdateVersion = release.versionString
        updateChecker.dismissAvailableUpdate()
    }

    /// Used by preview/screenshot tooling to seed snapshot disks synchronously without polling.
    public func injectShowcaseDisks(_ showcaseDisks: [PhysicalDisk]) {
        self.disks = showcaseDisks
        self.hasCompletedInitialScan = true
        self.historyRevision += 1
    }

    // MARK: - Refresh Triggers

    public func refreshAllNow(forceSmart: Bool = true) {
        let includeVirtual = settings.showVirtualDisks
        let tempInterval = TimeInterval(settings.refreshIntervals.tempSeconds)
        let topology = topologyCollector
        let io = ioCollector
        let smart = smartCollector

        workerQueue.async { [weak self] in
            let entries = topology.discoverDisks(includeVirtual: includeVirtual)

            var newDriverIDs: [String: UInt64] = [:]
            var newSmartIDs: [String: UInt64] = [:]
            var assembled: [PhysicalDisk] = []

            for entry in entries {
                var disk = entry.disk
                if let drv = entry.driverRegistryID {
                    newDriverIDs[disk.id] = drv
                    disk.io = io.sample(diskID: disk.id, driverRegistryID: drv)
                }
                if let sid = entry.smartServiceRegistryID, disk.smartChannel.isSupported {
                    newSmartIDs[disk.id] = sid
                    if forceSmart {
                        let hasIO = (disk.io.readBytesPerSec + disk.io.writeBytesPerSec) > 10_000
                        disk.smart = smart.readSmart(
                            serviceRegistryID: sid,
                            channel: disk.smartChannel,
                            isRotational: disk.isRotational,
                            hasRecentIOActivity: hasIO,
                            forceRead: true
                        )
                    }
                }
                assembled.append(disk)
            }

            DispatchQueue.main.async {
                guard let self else { return }
                self.driverIDs = newDriverIDs
                self.smartServiceIDs = newSmartIDs
                self.hasCompletedInitialScan = true

                // Preserve existing SMART readings when forceSmart == false
                let oldSmartByID = Dictionary(uniqueKeysWithValues: self.disks.compactMap { d in d.smart.map { (d.id, $0) } })
                let onlineIDs = Set(assembled.map(\.id))

                // Clean up stale eject errors for disconnected disks
                for id in Array(self.ejectErrors.keys) where !onlineIDs.contains(id) {
                    self.ejectErrors.removeValue(forKey: id)
                }

                for i in assembled.indices {
                    if assembled[i].smart == nil, let prevSmart = oldSmartByID[assembled[i].id] {
                        assembled[i].smart = prevSmart
                    }
                    if let temp = assembled[i].smart?.temperatureCelsius, temp > 0 {
                        self.historyStore.record(diskID: assembled[i].id, celsius: temp, expectedInterval: tempInterval)
                    }
                }

                self.disks = assembled
                self.autoFocusNewCriticalDiskIfNeeded(in: assembled)
                self.historyRevision += 1
                self.alertEngine.evaluate(disks: assembled, settings: self.settings)
                self.onMenuBarStateChanged?()
            }
        }
    }

    private func autoFocusNewCriticalDiskIfNeeded(in list: [PhysicalDisk]) {
        for disk in list {
            if disk.smart?.hasCriticalSmartAlert == true {
                if !autoFocusedCriticalIDs.contains(disk.id) {
                    autoFocusedCriticalIDs.insert(disk.id)
                    settings.lastExpandedDiskID = disk.id
                    break
                }
            } else {
                autoFocusedCriticalIDs.remove(disk.id)
            }
        }
    }

    private func pollIO() {
        guard !isDisplayInactive else { return }
        guard isPopoverOpen || (settings.showReadWrite && isStatusItemVisible) else { return }

        let currentDrivers = driverIDs
        let io = ioCollector
        workerQueue.async { [weak self] in
            var results: [String: IOMetrics] = [:]
            for (diskID, drvID) in currentDrivers {
                results[diskID] = io.sample(diskID: diskID, driverRegistryID: drvID)
            }
            DispatchQueue.main.async {
                guard let self else { return }
                var changed = false
                for i in self.disks.indices {
                    if let updated = results[self.disks[i].id] {
                        self.disks[i].io = updated
                        changed = true
                    }
                }
                if changed {
                    self.onMenuBarStateChanged?()
                }
            }
        }
    }

    /// Polls temperature only (respecting custom SMART lifetime interval: when `smartOption == .onOpenOnly`,
    /// preserves cached lifetime counters while updating temperature & curve).
    private func pollTemperature() {
        guard !isSystemAsleep else { return }
        guard isPopoverOpen || settings.showTemperature || settings.alertTempEnabled else { return }

        let snapshotDisks = disks
        let currentSmartIDs = smartServiceIDs
        let expectedInterval = TimeInterval((isScreenAsleep || isSessionLocked) ? 60 : settings.refreshIntervals.tempSeconds)
        let smart = smartCollector
        let updateLifetimeFields = isPopoverOpen

        workerQueue.async { [weak self] in
            var updates: [String: SmartMetrics] = [:]
            for disk in snapshotDisks {
                guard let sid = currentSmartIDs[disk.id], disk.smartChannel.isSupported else { continue }
                let hasIO = (disk.io.readBytesPerSec + disk.io.writeBytesPerSec) > 10_000
                if let reading = smart.readSmart(
                    serviceRegistryID: sid,
                    channel: disk.smartChannel,
                    isRotational: disk.isRotational,
                    hasRecentIOActivity: hasIO,
                    forceRead: false
                ) {
                    updates[disk.id] = reading
                }
            }

            DispatchQueue.main.async {
                guard let self, !updates.isEmpty else { return }
                let now = Date()
                for i in self.disks.indices {
                    let id = self.disks[i].id
                    guard let reading = updates[id] else { continue }

                    if updateLifetimeFields || self.disks[i].smart == nil {
                        self.disks[i].smart = reading
                    } else if let existing = self.disks[i].smart {
                        // Only update temperature while respecting user's custom SMART lifetime refresh cadence
                        self.disks[i].smart = existing.updatingTemperature(reading.temperatureCelsius, at: now)
                    }

                    if let temp = reading.temperatureCelsius, temp > 0 {
                        self.historyStore.record(diskID: id, celsius: temp, at: now, expectedInterval: expectedInterval)
                    }
                }
                self.autoFocusNewCriticalDiskIfNeeded(in: self.disks)
                self.historyRevision += 1
                self.alertEngine.evaluate(disks: self.disks, settings: self.settings, now: now)
                self.onMenuBarStateChanged?()
            }
        }
    }

    /// Lightweight capacity-only refresh (never re-walks IOKit, never steals IO cadence, never reads SMART).
    private func pollSpaceOnly() {
        guard !isDisplayInactive else { return }
        let snapshotDisks = disks
        let topology = topologyCollector
        workerQueue.async { [weak self] in
            let spaceMap = topology.refreshSpaceOnly(for: snapshotDisks)
            DispatchQueue.main.async {
                guard let self, !spaceMap.isEmpty else { return }
                for i in self.disks.indices {
                    if let updatedSpace = spaceMap[self.disks[i].id] {
                        self.disks[i].space = updatedSpace
                    }
                }
                self.alertEngine.evaluate(disks: self.disks, settings: self.settings)
                self.onMenuBarStateChanged?()
            }
        }
    }

    /// Full SMART lifetime refresh (power-on hours, health, TBW, spare, 0E) on user's configured schedule.
    private func pollSmartLifetime() {
        guard !isDisplayInactive else { return }
        let snapshotDisks = disks
        let currentSmartIDs = smartServiceIDs
        let smart = smartCollector
        let expectedInterval = TimeInterval(settings.refreshIntervals.tempSeconds)

        workerQueue.async { [weak self] in
            var updates: [String: SmartMetrics] = [:]
            for disk in snapshotDisks {
                guard let sid = currentSmartIDs[disk.id], disk.smartChannel.isSupported else { continue }
                let hasIO = (disk.io.readBytesPerSec + disk.io.writeBytesPerSec) > 10_000
                if let reading = smart.readSmart(
                    serviceRegistryID: sid,
                    channel: disk.smartChannel,
                    isRotational: disk.isRotational,
                    hasRecentIOActivity: hasIO,
                    forceRead: false
                ) {
                    updates[disk.id] = reading
                }
            }

            DispatchQueue.main.async {
                guard let self, !updates.isEmpty else { return }
                let now = Date()
                for i in self.disks.indices {
                    let id = self.disks[i].id
                    if let reading = updates[id] {
                        self.disks[i].smart = reading
                        if let temp = reading.temperatureCelsius, temp > 0 {
                            self.historyStore.record(diskID: id, celsius: temp, at: now, expectedInterval: expectedInterval)
                        }
                    }
                }
                self.autoFocusNewCriticalDiskIfNeeded(in: self.disks)
                self.historyRevision += 1
                self.alertEngine.evaluate(disks: self.disks, settings: self.settings, now: now)
                self.onMenuBarStateChanged?()
            }
        }
    }

    // MARK: - Timers & Power Management

    private func handleSettingsChanged(oldValue: AppSettings, newValue: AppSettings) {
        if oldValue.refreshIntervals != newValue.refreshIntervals ||
           oldValue.showReadWrite != newValue.showReadWrite ||
           oldValue.showTemperature != newValue.showTemperature ||
           oldValue.alertTempEnabled != newValue.alertTempEnabled ||
           oldValue.autoCheckUpdates != newValue.autoCheckUpdates {
            rebuildTimers()
        }
        if oldValue.showVirtualDisks != newValue.showVirtualDisks {
            refreshAllNow(forceSmart: false)
        }
        if oldValue.launchAtLogin != newValue.launchAtLogin {
            updateLaunchAtLogin(enabled: newValue.launchAtLogin)
        }
        onMenuBarStateChanged?()
    }

    private func rebuildTimers() {
        cancelAllTimers()
        guard !isSystemAsleep else { return }

        rebuildIOTimer()

        // Only run background temperature timer when needed (Popover open, tray temp enabled, or overheat alerts enabled)
        if isPopoverOpen || settings.showTemperature || settings.alertTempEnabled {
            let tempInterval = (isScreenAsleep || isSessionLocked) ? 60.0 : TimeInterval(settings.refreshIntervals.tempSeconds)
            tempTimer = makeTimer(interval: tempInterval, leeway: .milliseconds(500)) { [weak self] in
                self?.pollTemperature()
            }
        }

        if !isDisplayInactive {
            spaceTimer = makeTimer(interval: TimeInterval(settings.refreshIntervals.spaceSeconds), leeway: .seconds(2)) { [weak self] in
                self?.pollSpaceOnly()
            }

            if let smartSec = settings.refreshIntervals.smartOption.intervalSeconds {
                smartTimer = makeTimer(interval: smartSec, leeway: .seconds(5)) { [weak self] in
                    self?.pollSmartLifetime()
                }
            }
        }

        persistTimer = makeTimer(interval: 600, leeway: .seconds(30)) { [weak self] in
            self?.historyStore.saveToDisk(synchronous: false)
        }

        if settings.autoCheckUpdates {
            updateTimer = makeTimer(interval: 24 * 60 * 60, leeway: .seconds(600)) { [weak self] in
                guard let self else { return }
                Task { @MainActor in
                    await self.updateChecker.checkForUpdates(settings: self.settings, manual: false)
                }
            }
        }
    }

    private func rebuildIOTimer() {
        ioTimer?.cancel()
        ioTimer = nil
        guard !isDisplayInactive else { return }
        guard isPopoverOpen || (settings.showReadWrite && isStatusItemVisible) else { return }

        ioTimer = makeTimer(interval: TimeInterval(settings.refreshIntervals.ioSeconds), leeway: .milliseconds(100)) { [weak self] in
            self?.pollIO()
        }
    }

    private func cancelAllTimers() {
        ioTimer?.cancel(); ioTimer = nil
        tempTimer?.cancel(); tempTimer = nil
        spaceTimer?.cancel(); spaceTimer = nil
        smartTimer?.cancel(); smartTimer = nil
        persistTimer?.cancel(); persistTimer = nil
        updateTimer?.cancel(); updateTimer = nil
    }

    private func makeTimer(interval: TimeInterval, leeway: DispatchTimeInterval, handler: @escaping @MainActor () -> Void) -> DispatchSourceTimer {
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + interval, repeating: interval, leeway: leeway)
        timer.setEventHandler {
            MainActor.assumeIsolated {
                handler()
            }
        }
        timer.resume()
        return timer
    }

    private func registerSystemNotifications() {
        let ws = NSWorkspace.shared.notificationCenter
        let io = ioCollector

        workspaceObservers.append(ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.isSystemAsleep = true
                self.wakeTask?.cancel()
                self.wakeTask = nil
                self.cancelAllTimers()
                self.historyStore.saveToDisk(synchronous: false)
            }
        })

        workspaceObservers.append(ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.isSystemAsleep = false
                self.workerQueue.async { io.resetAllBaselines() }
                self.historyStore.markSleepGapForAll()

                self.wakeTask?.cancel()
                let task = DispatchWorkItem { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, !self.isSystemAsleep else { return }
                        self.refreshAllNow(forceSmart: true)
                        self.rebuildTimers()
                    }
                }
                self.wakeTask = task
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: task)
            }
        })

        workspaceObservers.append(ws.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.isScreenAsleep = true
                self?.rebuildTimers()
            }
        })

        workspaceObservers.append(ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.isScreenAsleep = false
                self.workerQueue.async { io.resetAllBaselines() }
                self.rebuildTimers()
            }
        })

        let handleMountChange: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.mountDebounceTask?.cancel()
                let task = DispatchWorkItem { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, !self.isSystemAsleep else { return }
                        self.workerQueue.async { io.resetAllBaselines() }
                        self.refreshAllNow(forceSmart: true)
                    }
                }
                self.mountDebounceTask = task
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: task)
            }
        }
        workspaceObservers.append(ws.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main, using: handleMountChange))
        workspaceObservers.append(ws.addObserver(forName: NSWorkspace.didUnmountNotification, object: nil, queue: .main, using: handleMountChange))

        let dnc = DistributedNotificationCenter.default()
        distributedObservers.append(dnc.addObserver(forName: NSNotification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.isSessionLocked = true
                self?.rebuildTimers()
            }
        })
        distributedObservers.append(dnc.addObserver(forName: NSNotification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.isSessionLocked = false
                self.workerQueue.async { io.resetAllBaselines() }
                self.rebuildTimers()
            }
        })
    }

    private func syncLaunchAtLoginFromSystem() {
        let status = launchManager.currentStatus()
        launchAtLoginStatus = status
        if settings.launchAtLogin != status.isEnabled {
            settings.launchAtLogin = status.isEnabled
        }
    }

    private func updateLaunchAtLogin(enabled: Bool) {
        let status = launchManager.setEnabled(enabled)
        launchAtLoginStatus = status
        if enabled && !status.isEnabled {
            settings.launchAtLogin = false
        }
    }
}
