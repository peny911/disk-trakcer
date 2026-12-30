import AppKit
import SwiftUI
import DiskTrackerCore

/// Owns the single composite `NSStatusItem` (array-backed for future multi-item split extensibility),
/// renders pixel-aligned CoreGraphics status images on demand, caches native tooltips to prevent 1Hz flicker,
/// and manages the `352pt` `NSPopover` with 20-second lazy content release to stay < 25 MB RSS.
@MainActor
public final class StatusBarController: NSObject, NSPopoverDelegate {

    private let engine: DiskMonitorEngine
    private let renderer = TrayRenderer()
    private let onOpenSettings: (SettingsTab) -> Void
    private let onQuit: () -> Void

    private var statusItems: [NSStatusItem] = []
    private var primaryStatusItem: NSStatusItem { statusItems[0] }

    private let popover = NSPopover()
    private var releaseTask: DispatchWorkItem?
    private var lastFingerprint: String = ""
    private var lastTooltip: String = ""
    private var lastPopoverCloseTime: Date = .distantPast
    private var visibilityObservation: NSKeyValueObservation?
    private var occlusionObserver: NSObjectProtocol?
    private var eventMonitor: Any?

    public init(
        engine: DiskMonitorEngine,
        onOpenSettings: @escaping (SettingsTab) -> Void,
        onQuit: @escaping () -> Void
    ) {
        self.engine = engine
        self.onOpenSettings = onOpenSettings
        self.onQuit = onQuit
        super.init()

        setupStatusItem()
        setupPopover()

        engine.onMenuBarStateChanged = { [weak self] in
            self?.refreshMenuBar()
        }
        refreshMenuBar()
    }

    deinit {
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
        }
        if let obs = occlusionObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.target = self
            button.action = #selector(togglePopover(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageOnly

            if let window = button.window {
                occlusionObserver = NotificationCenter.default.addObserver(
                    forName: NSWindow.didChangeOcclusionStateNotification,
                    object: window,
                    queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.updateEffectiveVisibility()
                    }
                }
            }
        }
        visibilityObservation = item.observe(\.isVisible, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor in
                self?.updateEffectiveVisibility()
            }
        }
        statusItems = [item]
    }

    private func updateEffectiveVisibility() {
        let itemVisible = primaryStatusItem.isVisible
        let windowVisible = primaryStatusItem.button?.window?.occlusionState.contains(.visible) ?? true
        engine.setStatusItemVisible(itemVisible && windowVisible)
    }

    private func setupPopover() {
        popover.contentSize = NSSize(width: 352, height: 420)
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
    }

    public func refreshMenuBar() {
        guard let button = primaryStatusItem.button else { return }

        let monitored = engine.monitoredMenuBarDisks
        let output = renderer.render(
            monitoredDisks: monitored,
            settings: engine.settings,
            hasCriticalAlert: engine.hasAnyCriticalAlert
        )

        if output.fingerprint != lastFingerprint {
            lastFingerprint = output.fingerprint
            primaryStatusItem.length = CGFloat(output.width)
            button.image = output.image
        }

        // Only update tooltip when text actually changes so hover tooltip never flickers at 1Hz
        let tip = buildTooltip()
        if tip != lastTooltip {
            lastTooltip = tip
            button.toolTip = tip
        }
    }

    private func buildTooltip() -> String {
        let list = engine.visiblePopoverDisks
        guard !list.isEmpty else { return "DiskTracker · 正在检测磁盘..." }

        let lines = list.map { disk -> String in
            let avail = ByteFormatter.formatCapacity(
                disk.space.availableBytes(alignWithFinder: engine.settings.alignSpaceWithFinder),
                binary: engine.settings.useBinaryUnits
            )
            let pct = Int(round(disk.space.usedFraction(alignWithFinder: engine.settings.alignSpaceWithFinder) * 100))
            let tempPart: String
            if let tempC = disk.smart?.temperatureCelsius {
                tempPart = " · \(ByteFormatter.formatTemperature(tempC, useFahrenheit: engine.settings.useFahrenheit))"
            } else {
                tempPart = ""
            }
            let rSpeed = disk.io.smoothedReadBytesPerSec
            let wSpeed = disk.io.smoothedWriteBytesPerSec
            let ioPart: String
            if rSpeed >= IOMetrics.idleDeadzoneBytesPerSec || wSpeed >= IOMetrics.idleDeadzoneBytesPerSec {
                ioPart = " · R \(ByteFormatter.formatMenuBarSpeed(rSpeed).text) / W \(ByteFormatter.formatMenuBarSpeed(wSpeed).text)"
            } else {
                ioPart = ""
            }
            return "\(disk.displayName)：可用 \(avail)（已用 \(pct)%）\(tempPart)\(ioPart)"
        }
        return (["DiskTracker"] + lines).joined(separator: "\n")
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        guard let button = primaryStatusItem.button else { return }

        if let event = NSApp.currentEvent, event.type == .rightMouseUp {
            if popover.isShown { closePopover() }
            showContextMenu(anchor: button)
            return
        }

        if popover.isShown {
            closePopover()
            return
        }

        // Prevent flash-close-reopen if the global outside-click monitor just dismissed the popover on mouseDown
        if Date().timeIntervalSince(lastPopoverCloseTime) < 0.18 {
            return
        }

        openPopover(anchor: button)
    }

    public func openPopover(anchor: NSStatusBarButton? = nil) {
        guard let button = anchor ?? primaryStatusItem.button else { return }
        releaseTask?.cancel()
        releaseTask = nil

        if popover.contentViewController == nil {
            let root = PopoverRootView(
                engine: engine,
                onOpenSettings: { [weak self] in
                    self?.closePopover()
                    self?.onOpenSettings(.menuBar)
                },
                onQuit: { [weak self] in
                    self?.closePopover()
                    self?.onQuit()
                }
            )
            let hosting = NSHostingController(rootView: root)
            hosting.sizingOptions = [.preferredContentSize]
            popover.contentViewController = hosting
        }

        engine.setPopoverOpen(true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        NSApp.activate(ignoringOtherApps: true)
        popover.contentViewController?.view.window?.makeKey()

        installOutsideClickMonitor()
    }

    public func closePopover() {
        lastPopoverCloseTime = Date()
        popover.performClose(nil)
    }

    private func showContextMenu(anchor: NSStatusBarButton) {
        let menu = NSMenu()
        menu.addItem(withTitle: "立即刷新", action: #selector(handleRefresh), keyEquivalent: "r").target = self
        menu.addItem(withTitle: "复制全部 SMART 报告", action: #selector(handleCopyReport), keyEquivalent: "").target = self
        menu.addItem(.separator())

        let launchItem = menu.addItem(withTitle: "登录 macOS 时自动启动", action: #selector(handleToggleLaunchAtLogin), keyEquivalent: "")
        launchItem.target = self
        launchItem.state = engine.settings.launchAtLogin ? .on : .off

        menu.addItem(withTitle: "检查更新...", action: #selector(handleCheckUpdates), keyEquivalent: "").target = self
        menu.addItem(withTitle: "偏好设置...", action: #selector(handleOpenSettings), keyEquivalent: ",").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出 DiskTracker", action: #selector(handleQuit), keyEquivalent: "q").target = self
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.height + 4), in: anchor)
    }

    @objc private func handleRefresh() { engine.refreshAllNow(forceSmart: true) }
    @objc private func handleCopyReport() { engine.copySmartReport() }
    @objc private func handleToggleLaunchAtLogin() { engine.settings.launchAtLogin.toggle() }
    @objc private func handleCheckUpdates() {
        engine.checkForUpdatesNow()
        onOpenSettings(.general)
    }
    @objc private func handleOpenSettings() { onOpenSettings(.menuBar) }
    @objc private func handleQuit() { onQuit() }

    private func installOutsideClickMonitor() {
        removeOutsideClickMonitor()
        eventMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.popover.isShown else { return }
                // Ignore clicks inside our own status button so leftMouseUp cleanly toggles closed once
                if let btn = self.primaryStatusItem.button, let win = btn.window {
                    let screenLoc = NSEvent.mouseLocation
                    if win.frame.contains(screenLoc) {
                        return
                    }
                }
                self.closePopover()
            }
        }
    }

    private func removeOutsideClickMonitor() {
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
            eventMonitor = nil
        }
    }

    // MARK: - NSPopoverDelegate

    public func popoverDidClose(_ notification: Notification) {
        lastPopoverCloseTime = Date()
        removeOutsideClickMonitor()
        engine.setPopoverOpen(false)

        // Lazy-release SwiftUI + Charts view hierarchy after 20s to keep idle memory < 25 MB
        releaseTask?.cancel()
        let task = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.popover.isShown else { return }
                self.popover.contentViewController = nil
            }
        }
        releaseTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 20.0, execute: task)
    }
}
