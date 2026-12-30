import Foundation
import UserNotifications

public struct DiskAlertEvent: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case overheat(celsius: Int, threshold: Int)
        case criticalSmart(mediaErrors: UInt64, criticalWarning: UInt8, spare: UInt8)
        case lowSpace(availablePercent: Int, availableText: String)
    }

    public let diskID: String
    public let diskName: String
    public let kind: Kind
    public let timestamp: Date
}

/// Anti-spam alert engine featuring:
/// - 5°C hysteresis reset for temperature alerts
/// - 30s sustained overheat duration gate before firing
/// - 30m cooldown per disk for temperature alerts / 60m for low space
/// - Immediate zero-delay firing for 0E Media Errors & Critical Warning flags
public final class AlertEngine {

    private struct TempAlertState {
        var overheatStart: Date?
        var latched: Bool = false
        var lastNotifiedAt: Date?
    }

    private var tempStates: [String: TempAlertState] = [:]
    private var lastCriticalSignature: [String: String] = [:]
    private var lastLowSpaceNotifiedAt: [String: Date] = [:]

    private let hysteresisC: Int = 5
    private let sustainedSeconds: TimeInterval = 30
    private let tempCooldownSeconds: TimeInterval = 30 * 60
    private let lowSpaceCooldownSeconds: TimeInterval = 60 * 60
    private let deliverSystemNotifications: Bool

    public init(deliverSystemNotifications: Bool = true) {
        self.deliverSystemNotifications = deliverSystemNotifications
    }

    public func requestAuthorizationIfNeeded() {
        guard deliverSystemNotifications, isRunningInAppBundle else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    @discardableResult
    public func evaluate(disks: [PhysicalDisk], settings: AppSettings, now: Date = Date()) -> [DiskAlertEvent] {
        var events: [DiskAlertEvent] = []

        for disk in disks {
            // 1. Critical SMART (0E / Critical Warning / Low Spare) — immediate, never throttled by duration gate
            if settings.alertCriticalSmartEnabled, let smart = disk.smart, smart.hasCriticalSmartAlert {
                let sig = "\(smart.mediaErrors)-\(smart.criticalWarning)-\(smart.availableSpare)"
                if lastCriticalSignature[disk.id] != sig {
                    lastCriticalSignature[disk.id] = sig
                    let ev = DiskAlertEvent(
                        diskID: disk.id,
                        diskName: disk.displayName,
                        kind: .criticalSmart(
                            mediaErrors: smart.mediaErrors,
                            criticalWarning: smart.criticalWarning,
                            spare: smart.availableSpare
                        ),
                        timestamp: now
                    )
                    events.append(ev)
                    postNotification(for: ev, settings: settings)
                }
            } else {
                lastCriticalSignature.removeValue(forKey: disk.id)
            }

            // 2. Overheat with hysteresis + 30s sustained duration + 30m cooldown
            if settings.alertTempEnabled, let temp = disk.smart?.temperatureCelsius {
                let (_, alertThreshold) = settings.tempThresholds(for: disk)
                var state = tempStates[disk.id] ?? TempAlertState()

                if temp >= alertThreshold {
                    if state.overheatStart == nil {
                        state.overheatStart = now
                    }
                    let elapsed = now.timeIntervalSince(state.overheatStart ?? now)
                    let cooldownClear = state.lastNotifiedAt.map { now.timeIntervalSince($0) >= tempCooldownSeconds } ?? true

                    if !state.latched && elapsed >= sustainedSeconds && cooldownClear {
                        state.latched = true
                        state.lastNotifiedAt = now
                        let ev = DiskAlertEvent(
                            diskID: disk.id,
                            diskName: disk.displayName,
                            kind: .overheat(celsius: temp, threshold: alertThreshold),
                            timestamp: now
                        )
                        events.append(ev)
                        postNotification(for: ev, settings: settings)
                    }
                } else {
                    state.overheatStart = nil
                    // Hysteresis reset: only unlatch when temp cools 5°C below threshold
                    if temp <= (alertThreshold - hysteresisC) {
                        state.latched = false
                    }
                }
                tempStates[disk.id] = state
            }

            // 3. Low disk space (Finder-aligned available %)
            if settings.alertLowSpaceEnabled && disk.space.totalBytes > 0 {
                let usedFraction = disk.space.usedFraction(alignWithFinder: settings.alignSpaceWithFinder)
                let availPct = max(0, Int(round((1.0 - usedFraction) * 100.0)))
                if availPct < settings.lowSpacePercentThreshold {
                    let cooldownClear = lastLowSpaceNotifiedAt[disk.id].map { now.timeIntervalSince($0) >= lowSpaceCooldownSeconds } ?? true
                    if cooldownClear {
                        lastLowSpaceNotifiedAt[disk.id] = now
                        let availText = ByteFormatter.formatCapacity(
                            disk.space.availableBytes(alignWithFinder: settings.alignSpaceWithFinder),
                            binary: settings.useBinaryUnits
                        )
                        let ev = DiskAlertEvent(
                            diskID: disk.id,
                            diskName: disk.displayName,
                            kind: .lowSpace(availablePercent: availPct, availableText: availText),
                            timestamp: now
                        )
                        events.append(ev)
                        postNotification(for: ev, settings: settings)
                    }
                }
            }
        }

        return events
    }

    private var isRunningInAppBundle: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    private func postNotification(for event: DiskAlertEvent, settings: AppSettings) {
        guard deliverSystemNotifications, isRunningInAppBundle else { return }

        let content = UNMutableNotificationContent()
        content.sound = .default

        let kindTag: String
        switch event.kind {
        case .criticalSmart(let mediaErrors, let cw, let spare):
            kindTag = "smart"
            content.title = "严重警告：\(event.diskName) 检测到 SMART 异常"
            content.body = "介质错误 (0E): \(mediaErrors)，Critical Warning: 0x\(String(cw, radix: 16).uppercased())，备用块: \(spare)%。请立即备份重要数据！"
        case .overheat(let celsius, let threshold):
            kindTag = "temp"
            let tStr = ByteFormatter.formatTemperature(celsius, useFahrenheit: settings.useFahrenheit)
            let thStr = ByteFormatter.formatTemperature(threshold, useFahrenheit: settings.useFahrenheit)
            content.title = "磁盘高温提醒：\(event.diskName)"
            content.body = "当前温度 \(tStr) 已持续超过设定阈值 \(thStr)，请注意散热。"
        case .lowSpace(let availPct, let availText):
            kindTag = "space"
            content.title = "磁盘空间不足：\(event.diskName)"
            content.body = "剩余可用空间仅剩 \(availText)（\(availPct)%），建议及时清理。"
        }

        let request = UNNotificationRequest(
            identifier: "disktracker-\(event.diskID)-\(kindTag)-\(Int(event.timestamp.timeIntervalSince1970))",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }
}
