import AppKit
import SwiftUI
import DiskTrackerCore

@main
@MainActor
final class DiskTrackerApplication: NSObject, NSApplicationDelegate, NSWindowDelegate {

    private var engine: DiskMonitorEngine!
    private var statusBarController: StatusBarController!
    private var settingsWindow: NSWindow?

    static func main() {
        let args = CommandLine.arguments
        if let idx = args.firstIndex(of: "--export-screenshots"), idx + 1 < args.count {
            let app = NSApplication.shared
            app.setActivationPolicy(.prohibited)
            let outURL = URL(fileURLWithPath: args[idx + 1], isDirectory: true)
            ScreenshotExporter.exportAll(to: outURL)
            return
        }

        let app = NSApplication.shared
        let delegate = DiskTrackerApplication()
        app.delegate = delegate
        app.setActivationPolicy(.accessory) // Pure Menu Bar utility (no Dock icon)
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        engine = DiskMonitorEngine()
        statusBarController = StatusBarController(
            engine: engine,
            onOpenSettings: { [weak self] tab in self?.openSettingsWindow(initialTab: tab) },
            onQuit: { NSApp.terminate(nil) }
        )
        engine.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        engine?.stop()
    }

    private func openSettingsWindow(initialTab: SettingsTab = .menuBar) {
        if let existing = settingsWindow {
            existing.contentViewController = NSHostingController(rootView: SettingsWindowView(engine: engine, initialTab: initialTab))
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let root = SettingsWindowView(engine: engine, initialTab: initialTab)
        let hosting = NSHostingController(rootView: root)
        let window = NSWindow(contentViewController: hosting)
        window.title = "DiskTracker 偏好设置"
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.isReleasedWhenClosed = false
        window.center()
        window.delegate = self
        settingsWindow = window

        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        // Release Settings view hierarchy when closed to keep idle memory < 25 MB
        if (notification.object as? NSWindow) === settingsWindow {
            settingsWindow?.contentViewController = nil
            settingsWindow = nil
        }
    }
}
