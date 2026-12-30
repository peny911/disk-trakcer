import Foundation
import ServiceManagement

public enum LaunchAtLoginStatus: Equatable, Sendable {
    case enabled
    case requiresApproval
    case disabled
    case unavailable(reason: String)

    public var isEnabled: Bool {
        self == .enabled || self == .requiresApproval
    }

    public var badgeText: String {
        switch self {
        case .enabled: return "已开启"
        case .requiresApproval: return "需在系统设置中允许"
        case .disabled: return "未开启"
        case .unavailable(let reason): return reason
        }
    }
}

/// Manages Launch at Login reliably across both Developer-ID notarized builds (`SMAppService.mainApp`)
/// and free open-source ad-hoc signed builds (automatic fallback to a clean user LaunchAgent plist).
public final class LaunchAtLoginManager: Sendable {

    private let bundleIdentifier: String
    private let launchAgentURL: URL

    public init(bundleIdentifier: String = "com.disktracker.app") {
        self.bundleIdentifier = bundleIdentifier
        let home = FileManager.default.homeDirectoryForCurrentUser
        self.launchAgentURL = home
            .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
            .appendingPathComponent("\(bundleIdentifier).plist")
    }

    public var isRunningInsideAppBundle: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }

    public func currentStatus() -> LaunchAtLoginStatus {
        if isRunningInsideAppBundle {
            switch SMAppService.mainApp.status {
            case .enabled:
                return .enabled
            case .requiresApproval:
                return .requiresApproval
            case .notRegistered, .notFound:
                break
            @unknown default:
                break
            }
        }
        if FileManager.default.fileExists(atPath: launchAgentURL.path) {
            return .enabled
        }
        return .disabled
    }

    @discardableResult
    public func setEnabled(_ enabled: Bool) -> LaunchAtLoginStatus {
        if enabled {
            return enable()
        } else {
            return disable()
        }
    }

    public func openSystemLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    private func enable() -> LaunchAtLoginStatus {
        // 1. Prefer official macOS SMAppService when running from a .app bundle
        if isRunningInsideAppBundle {
            do {
                try SMAppService.mainApp.register()
                // Clean up any legacy fallback plist if SMAppService succeeded
                try? FileManager.default.removeItem(at: launchAgentURL)
                return currentStatus()
            } catch {
                // Fall through to standard per-user LaunchAgent plist (handles ad-hoc signed builds smoothly)
            }
        }

        // 2. Fallback: standard ~/Library/LaunchAgents/com.disktracker.app.plist
        guard let targetPath = resolvedLaunchTargetPath() else {
            return .unavailable(reason: "无法定位应用路径")
        }

        let programArgs: [String]
        if targetPath.hasSuffix(".app") {
            programArgs = ["/usr/bin/open", "-a", targetPath]
        } else {
            programArgs = [targetPath]
        }

        let plist: [String: Any] = [
            "Label": bundleIdentifier,
            "ProgramArguments": programArgs,
            "RunAtLoad": true,
            "ProcessType": "Interactive"
        ]

        do {
            let dir = launchAgentURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: launchAgentURL, options: [.atomic])
            return .enabled
        } catch {
            return .unavailable(reason: "写入自启配置失败")
        }
    }

    private func disable() -> LaunchAtLoginStatus {
        if isRunningInsideAppBundle {
            try? SMAppService.mainApp.unregister()
        }
        try? FileManager.default.removeItem(at: launchAgentURL)
        return currentStatus()
    }

    private func resolvedLaunchTargetPath() -> String? {
        if isRunningInsideAppBundle {
            return Bundle.main.bundleURL.path
        }
        return Bundle.main.executableURL?.path
    }
}
