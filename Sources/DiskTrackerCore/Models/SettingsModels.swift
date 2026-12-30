import Foundation

public enum TrayPreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case minimal
    case balanced
    case power
    case dual
    case custom

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .minimal: return "极简锚点"
        case .balanced: return "轻盈核心"
        case .power: return "效能全览"
        case .dual: return "双盘双显"
        case .custom: return "自定义"
        }
    }
}

public enum TraySpaceStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case filled
    case donut
    case dualBar

    public var id: String { rawValue }
}

public enum TraySpaceTextMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case none
    case free
    case percent

    public var id: String { rawValue }
}

public enum TrayTempMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case hottest
    case primaryOnly
    case dual

    public var id: String { rawValue }
}

public enum SmartRefreshOption: String, Codable, CaseIterable, Identifiable, Sendable {
    case seconds30 = "30s"
    case seconds60 = "60s"
    case minutes5 = "5m"
    case minutes10 = "10m"
    case onOpenOnly = "manual"

    public var id: String { rawValue }

    public var displayLabel: String {
        switch self {
        case .seconds30: return "30 秒"
        case .seconds60: return "60 秒（默认）"
        case .minutes5: return "5 分钟"
        case .minutes10: return "10 分钟"
        case .onOpenOnly: return "仅打开面板时"
        }
    }

    public var compactLabel: String {
        switch self {
        case .onOpenOnly: return "按需"
        default: return rawValue
        }
    }

    public var intervalSeconds: TimeInterval? {
        switch self {
        case .seconds30: return 30
        case .seconds60: return 60
        case .minutes5: return 300
        case .minutes10: return 600
        case .onOpenOnly: return nil
        }
    }
}

public struct RefreshIntervals: Codable, Equatable, Sendable {
    public var ioSeconds: Int
    public var tempSeconds: Int
    public var spaceSeconds: Int
    public var smartOption: SmartRefreshOption

    public init(
        ioSeconds: Int = 1,
        tempSeconds: Int = 5,
        spaceSeconds: Int = 15,
        smartOption: SmartRefreshOption = .seconds60
    ) {
        self.ioSeconds = max(1, ioSeconds)
        self.tempSeconds = max(5, tempSeconds)
        self.spaceSeconds = max(15, spaceSeconds)
        self.smartOption = smartOption
    }
}

public struct MonitoredDiskRule: Codable, Equatable, Sendable {
    public let hardwareID: String
    public var showInMenuBar: Bool
    public var hideInPopover: Bool
    public var shortTag: String
    public var customWarnTempC: Int?
    public var customAlertTempC: Int?

    public init(
        hardwareID: String,
        showInMenuBar: Bool,
        hideInPopover: Bool = false,
        shortTag: String,
        customWarnTempC: Int? = nil,
        customAlertTempC: Int? = nil
    ) {
        self.hardwareID = hardwareID
        self.showInMenuBar = showInMenuBar
        self.hideInPopover = hideInPopover
        self.shortTag = String(shortTag.prefix(3)).uppercased()
        self.customWarnTempC = customWarnTempC
        self.customAlertTempC = customAlertTempC
    }
}

public enum NotchWidthTier: Sendable {
    case optimal     // <= 65 pt
    case comfortable // 66...100 pt
    case crowded     // 101...140 pt
    case overflow    // > 140 pt

    public var label: String {
        switch self {
        case .optimal: return "刘海极佳"
        case .comfortable: return "标准舒适"
        case .crowded: return "14\" 刘海偏宽预警"
        case .overflow: return "极易被刘海折叠"
        }
    }
}

public struct AppSettings: Codable, Equatable, Sendable {
    public var preset: TrayPreset
    public var showSpacePie: Bool
    public var spaceStyle: TraySpaceStyle
    public var spaceTextMode: TraySpaceTextMode
    public var showTemperature: Bool
    public var tempMode: TrayTempMode
    public var showReadWrite: Bool

    /// Keyed by PhysicalDisk.id (hardware serial number / volume UUID)
    public var diskRules: [String: MonitoredDiskRule]
    public var lastExpandedDiskID: String?
    public var showVirtualDisks: Bool

    public var refreshIntervals: RefreshIntervals
    public var useFahrenheit: Bool
    public var useBinaryUnits: Bool
    public var alignSpaceWithFinder: Bool
    public var launchAtLogin: Bool
    public var autoCheckUpdates: Bool
    public var ignoredUpdateVersion: String?
    public var customGitHubRepo: String

    // Alert thresholds
    public var internalWarnTempC: Int
    public var internalAlertTempC: Int
    public var externalWarnTempC: Int
    public var externalAlertTempC: Int
    public var alertTempEnabled: Bool
    public var alertCriticalSmartEnabled: Bool
    public var alertLowSpaceEnabled: Bool
    public var lowSpacePercentThreshold: Int

    public init() {
        self.preset = .balanced
        self.showSpacePie = true
        self.spaceStyle = .filled
        self.spaceTextMode = .none
        self.showTemperature = true
        self.tempMode = .hottest
        self.showReadWrite = false

        self.diskRules = [:]
        self.lastExpandedDiskID = nil
        self.showVirtualDisks = false

        self.refreshIntervals = RefreshIntervals()
        self.useFahrenheit = false
        self.useBinaryUnits = false
        self.alignSpaceWithFinder = true
        self.launchAtLogin = false
        self.autoCheckUpdates = true
        self.ignoredUpdateVersion = nil
        self.customGitHubRepo = ""

        self.internalWarnTempC = 55
        self.internalAlertTempC = 65
        self.externalWarnTempC = 60
        self.externalAlertTempC = 70
        self.alertTempEnabled = true
        self.alertCriticalSmartEnabled = true
        self.alertLowSpaceEnabled = true
        self.lowSpacePercentThreshold = 10
    }

    public func isMonitoredInMenuBar(_ disk: PhysicalDisk) -> Bool {
        if let rule = diskRules[disk.id] {
            return rule.showInMenuBar
        }
        // Out-of-the-box default: only built-in boot disk is checked for menu bar!
        return disk.isBootDisk
    }

    public func isHiddenInPopover(_ disk: PhysicalDisk) -> Bool {
        diskRules[disk.id]?.hideInPopover ?? false
    }

    public func shortTag(for disk: PhysicalDisk) -> String {
        if let custom = diskRules[disk.id]?.shortTag, !custom.isEmpty {
            return String(custom.prefix(3)).uppercased()
        }
        return disk.defaultShortTag
    }

    public func tempThresholds(for disk: PhysicalDisk) -> (warn: Int, alert: Int) {
        if let rule = diskRules[disk.id] {
            let defaultWarn = disk.isInternal ? internalWarnTempC : externalWarnTempC
            let defaultAlert = disk.isInternal ? internalAlertTempC : externalAlertTempC
            return (rule.customWarnTempC ?? defaultWarn, rule.customAlertTempC ?? defaultAlert)
        }
        return disk.isInternal
            ? (internalWarnTempC, internalAlertTempC)
            : (externalWarnTempC, externalAlertTempC)
    }

    public mutating func applyPreset(_ preset: TrayPreset, monitoredCount: Int, monitoredSmartCount: Int) {
        switch preset {
        case .minimal:
            self.preset = .minimal
            self.showSpacePie = true
            self.spaceStyle = .filled
            self.spaceTextMode = .none
            self.showTemperature = false
            self.showReadWrite = false
        case .balanced:
            self.preset = .balanced
            self.showSpacePie = true
            self.spaceStyle = .filled
            self.spaceTextMode = .none
            self.showTemperature = true
            self.tempMode = .hottest
            self.showReadWrite = false
        case .power:
            self.preset = .power
            self.showSpacePie = true
            self.spaceStyle = .filled
            self.spaceTextMode = .none
            self.showTemperature = true
            self.tempMode = .hottest
            self.showReadWrite = true
        case .dual:
            guard monitoredCount >= 2 else { return }
            self.preset = .dual
            self.showSpacePie = true
            self.spaceStyle = .dualBar
            self.spaceTextMode = .none
            self.showTemperature = true
            self.tempMode = monitoredSmartCount >= 2 ? .dual : .hottest
            self.showReadWrite = true
        case .custom:
            self.preset = .custom
        }
    }

    /// Counts total disks configured as monitored (including offline external drives remembered by hardware ID)
    /// so temporarily unplugging a 2nd drive does not wipe the user's dual-disk preference.
    public func persistedMonitoredCount(onlineDisks: [PhysicalDisk]) -> Int {
        var ids = Set<String>()
        for (id, rule) in diskRules where rule.showInMenuBar {
            ids.insert(id)
        }
        for disk in onlineDisks where isMonitoredInMenuBar(disk) {
            ids.insert(disk.id)
        }
        return ids.count
    }

    /// Reconciles active dual-disk styles when the user manually unchecks disks in Preferences.
    public mutating func reconcileDualModeAfterManualSelectionChange(monitoredCount: Int, monitoredSmartCount: Int) {
        if monitoredCount < 2 {
            if spaceStyle == .dualBar { spaceStyle = .filled }
            if preset == .dual { preset = showReadWrite ? .power : .balanced }
        }
        if monitoredSmartCount < 2 && tempMode == .dual {
            tempMode = .hottest
        }
    }

    /// Deterministic integer menu bar width in points (shared by TrayRenderer and Settings Notch Safety Ruler).
    public func estimatedMenuBarWidth(monitoredCount: Int, monitoredSmartCount: Int, hasCriticalAlert: Bool) -> Int {
        var segments = 0
        var width = 8 // 4pt left + 4pt right optical padding

        if monitoredCount > 0 && showSpacePie {
            let useDualBar = (spaceStyle == .dualBar && monitoredCount >= 2)
            width += useDualBar ? 20 : 16
            if !useDualBar {
                switch spaceTextMode {
                case .none: break
                case .free: width += 3 + 34
                case .percent: width += 3 + 26
                }
            }
            segments += 1
        }

        if monitoredSmartCount > 0 && showTemperature {
            if segments > 0 { width += 8 }
            let useDualTemp = (tempMode == .dual && monitoredSmartCount >= 2)
            if useDualTemp {
                width += useFahrenheit ? 54 : 48
            } else {
                width += useFahrenheit ? 32 : 26
            }
            segments += 1
        }

        if monitoredCount > 0 && showReadWrite {
            if segments > 0 { width += 8 }
            width += 44
            segments += 1
        }

        if hasCriticalAlert {
            if segments > 0 { width += 8 }
            width += 12
            segments += 1
        }

        if segments == 0 {
            return 24 // Fallback minimalist anchor icon (16pt + 8pt padding)
        }
        return width
    }

    public static func notchTier(forWidth width: Int) -> NotchWidthTier {
        if width <= 65 { return .optimal }
        if width <= 100 { return .comfortable }
        if width <= 140 { return .crowded }
        return .overflow
    }
}

public final class SettingsStore {
    private let key = "com.disktracker.app.settings.v1"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func load() -> AppSettings {
        guard let data = defaults.data(forKey: key),
              let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) else {
            return AppSettings()
        }
        return decoded
    }

    public func save(_ settings: AppSettings) {
        if let data = try? JSONEncoder().encode(settings) {
            defaults.set(data, forKey: key)
        }
    }
}
