import AppKit
import SwiftUI
import DiskTrackerCore

/// Headless `@2x` Retina screenshot renderer for README & release documentation.
/// Renders our ACTUAL native SwiftUI views (`PopoverRootView`, `SettingsWindowView`) and CoreGraphics `TrayRenderer`
/// using live-shaped telemetry so documentation screenshots always match the real app pixel-for-pixel.
@MainActor
enum ScreenshotExporter {

    static func exportAll(to directoryURL: URL) {
        let fm = FileManager.default
        try? fm.createDirectory(at: directoryURL, withIntermediateDirectories: true)

        let (engine, mockDisks) = makeShowcaseEngine()
        let renderer = TrayRenderer()

        // 1. Popover Dark & Light side-by-side showcase
        let popDark = renderSwiftUIView(
            PopoverRootView(engine: engine, onOpenSettings: {}, onQuit: {})
                .background(Color(red: 0.12, green: 0.13, blue: 0.17))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.white.opacity(0.16), lineWidth: 1)),
            size: NSSize(width: 352, height: 472),
            appearance: .darkAqua
        )

        let popLight = renderSwiftUIView(
            PopoverRootView(engine: engine, onOpenSettings: {}, onQuit: {})
                .background(Color(red: 0.96, green: 0.97, blue: 0.99))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.black.opacity(0.12), lineWidth: 1)),
            size: NSSize(width: 352, height: 472),
            appearance: .aqua
        )

        // 2. Settings Window (Menu Bar Tab + Disks Tab)
        let settingsMenuBar = renderSwiftUIView(
            SettingsWindowView(engine: engine)
                .background(Color(nsColor: .windowBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.white.opacity(0.16), lineWidth: 1)),
            size: NSSize(width: 540, height: 560),
            appearance: .darkAqua
        )

        let settingsDisks = renderSwiftUIView(
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    ForEach(SettingsTab.allCases) { tab in
                        HStack(spacing: 5) {
                            Image(systemName: tab.symbol).font(.system(size: 12))
                            Text(tab.rawValue).font(.system(size: 12, weight: tab == .disks ? .semibold : .medium))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(tab == .disks ? Color.accentColor : Color.clear)
                        .foregroundStyle(tab == .disks ? Color.white : Color.secondary)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color.primary.opacity(0.03))
                Divider()
                DisksSettingsTab(engine: engine)
            }
            .frame(width: 540, height: 460)
            .background(Color(nsColor: .windowBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.white.opacity(0.16), lineWidth: 1)),
            size: NSSize(width: 540, height: 460),
            appearance: .darkAqua
        )

        // 3. Compose Hero Overview Banner (1280 x 740 @2x): macOS Menu Bar + Popover + Settings on lush dark gradient
        if let heroData = composeHeroBanner(
            renderer: renderer,
            disks: mockDisks,
            settings: engine.settings,
            popoverImage: popDark,
            settingsImage: settingsMenuBar
        ) {
            try? heroData.write(to: directoryURL.appendingPathComponent("hero-overview.png"))
        }

        // 4. Compose Menu Bar 4 Presets Showcase (Dark & Light)
        if let barData = composeMenuBarShowcase(renderer: renderer, disks: mockDisks) {
            try? barData.write(to: directoryURL.appendingPathComponent("menubar-presets.png"))
        }

        // 5. Compose Popover Dark + Light Comparison
        if let popPairData = composeSideBySide(
            leftImage: popDark,
            leftTitle: "Dark Mode · 暗色毛玻璃",
            rightImage: popLight,
            rightTitle: "Light Mode · 浅色通透",
            canvasSize: NSSize(width: 860, height: 560)
        ) {
            try? popPairData.write(to: directoryURL.appendingPathComponent("popover-dark-light.png"))
        }

        // 6. Compose Settings Showcase (Menu Bar Tab + Disks Tab)
        if let setData = composeSettingsShowcase(menuBarImg: settingsMenuBar, disksImg: settingsDisks) {
            try? setData.write(to: directoryURL.appendingPathComponent("settings-overview.png"))
        }

        print("Exported real-app @2x screenshots to \(directoryURL.path)")
    }

    // MARK: - Showcase Engine with Live-Shaped Data + Realistic 24h Curve with Sleep Gap

    private static func makeShowcaseEngine() -> (DiskMonitorEngine, [PhysicalDisk]) {
        let tmpHist = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("dt_shot_hist_\(UUID().uuidString).json")
        let history = TempHistoryStore(storageURL: tmpHist)

        // Read real hardware first so numbers reflect real macOS Apple Silicon + Samsung 990 PRO if present
        let topology = DiskTopologyCollector()
        let smartCol = SmartCollector()
        let discovered = topology.discoverDisks(includeVirtual: false)

        var showcaseDisks: [PhysicalDisk] = []
        for entry in discovered {
            var d = entry.disk
            if let sid = entry.smartServiceRegistryID, d.smartChannel.isSupported {
                d.smart = smartCol.readSmart(
                    serviceRegistryID: sid,
                    channel: d.smartChannel,
                    isRotational: d.isRotational,
                    hasRecentIOActivity: true,
                    forceRead: true
                )
            }
            // Give pleasant realistic live IO figures for screenshot clarity
            if d.isBootDisk {
                d.io = IOMetrics(readBytesPerSec: 186_000_000, writeBytesPerSec: 42_000_000)
            } else {
                d.io = IOMetrics(readBytesPerSec: 540_000_000, writeBytesPerSec: 168_000_000)
            }
            showcaseDisks.append(d)
        }

        // Ensure at least 2 realistic disks even in minimal CI environments
        if showcaseDisks.isEmpty {
            showcaseDisks = [
                PhysicalDisk(
                    id: "APPLE-INT-001", bsdName: "disk0", displayName: "Macintosh HD", modelName: "APPLE SSD AP1024Z",
                    serialNumber: "C02APP1024Z99", firmwareRevision: "3975.60", interfaceDescription: "Apple NVMe · PCIe",
                    isInternal: true, isBootDisk: true, isRotational: false, isTimeMachine: false, isVirtual: false,
                    primaryMountURL: URL(fileURLWithPath: "/"), smartChannel: .nvme,
                    space: SpaceMetrics(totalBytes: 1_000_000_000_000, finderAvailableBytes: 388_000_000_000, trueFreeBytes: 318_000_000_000, isAPFS: true),
                    io: IOMetrics(readBytesPerSec: 186_000_000, writeBytesPerSec: 42_000_000),
                    smart: SmartMetrics(channel: .nvme, temperatureCelsius: 41, criticalWarning: 0, availableSpare: 100, availableSpareThreshold: 10, percentageUsed: 2, dataUnitsRead: 32_000_000, dataUnitsWritten: 48_000_000, powerCycles: 412, powerOnHours: 1842, unsafeShutdowns: 2, mediaErrors: 0, errorInfoLogEntries: 0)
                )
            ]
        }

        // Populate realistic continuous 1h temperature curve (2-min intervals stay continuous, plus an earlier 12-min sleep gap)
        let now = Date()
        for (idx, d) in showcaseDisks.enumerated() {
            let base = d.smart?.temperatureCelsius ?? (idx == 0 ? 41 : 45)
            // Segment 1: -58m .. -42m (before brief sleep)
            for m in stride(from: 58, through: 42, by: -2) {
                let wave = Int(round(sin(Double(m) / 7.0) * 2.5))
                history.record(diskID: d.id, celsius: max(28, base - 2 + wave), at: now.addingTimeInterval(Double(-m) * 60.0), expectedInterval: 60)
            }
            // Brief sleep gap (-42m .. -30m = 12 min > 3 min threshold -> clean single gap!)
            // Segment 2: -30m .. now (smooth active workload curve!)
            for m in stride(from: 30, through: 0, by: -2) {
                let wave = Int(round(sin(Double(30 - m) / 5.5) * 3.5 + cos(Double(m) / 9.0) * 1.5))
                history.record(diskID: d.id, celsius: max(28, base + wave), at: now.addingTimeInterval(Double(-m) * 60.0), expectedInterval: 60)
            }
        }

        let suiteName = "com.disktracker.screenshot.\(UUID().uuidString)"
        let tmpDefaults = UserDefaults(suiteName: suiteName)!
        let store = SettingsStore(defaults: tmpDefaults)
        var settings = AppSettings()
        for d in showcaseDisks.prefix(2) {
            settings.diskRules[d.id] = MonitoredDiskRule(hardwareID: d.id, showInMenuBar: true, shortTag: d.defaultShortTag)
        }
        settings.applyPreset(.power, monitoredCount: min(2, showcaseDisks.count), monitoredSmartCount: min(2, showcaseDisks.count))
        settings.lastExpandedDiskID = showcaseDisks.first?.id
        store.save(settings)

        let engine = DiskMonitorEngine(settingsStore: store, historyStore: history)
        engine.injectShowcaseDisks(showcaseDisks)
        return (engine, showcaseDisks)
    }

    // MARK: - SwiftUI Offscreen @2x Renderer

    private static func renderSwiftUIView<V: View>(_ view: V, size: NSSize, appearance name: NSAppearance.Name) -> NSImage {
        let hosting = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        hosting.appearance = NSAppearance(named: name)
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.wantsLayer = true
        hosting.layoutSubtreeIfNeeded()

        let scale: CGFloat = 2.0
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(size.width * scale),
            pixelsHigh: Int(size.height * scale),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        rep.size = size

        NSGraphicsContext.saveGraphicsState()
        let ctx = NSGraphicsContext(bitmapImageRep: rep)!
        NSGraphicsContext.current = ctx
        NSAppearance(named: name)?.performAsCurrentDrawingAppearance {
            hosting.displayIgnoringOpacity(hosting.bounds, in: ctx)
        }
        NSGraphicsContext.restoreGraphicsState()

        let img = NSImage(size: size)
        img.addRepresentation(rep)
        return img
    }

    // MARK: - Composite Canvas Helpers

    private static func makeCanvas(size: NSSize, draw: (CGContext) -> Void) -> Data? {
        let scale: CGFloat = 2.0
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(size.width * scale),
            pixelsHigh: Int(size.height * scale),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        rep.size = size

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        if let ctx = NSGraphicsContext.current?.cgContext {
            draw(ctx)
        }
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }

    private static func drawMacWallpaper(ctx: CGContext, size: NSSize, dark: Bool) {
        let cs = CGColorSpaceCreateDeviceRGB()
        let bgColors: [CGColor] = dark
            ? [NSColor(srgbRed: 0.06, green: 0.08, blue: 0.14, alpha: 1).cgColor, NSColor(srgbRed: 0.04, green: 0.05, blue: 0.10, alpha: 1).cgColor]
            : [NSColor(srgbRed: 0.87, green: 0.92, blue: 0.99, alpha: 1).cgColor, NSColor(srgbRed: 0.93, green: 0.95, blue: 0.99, alpha: 1).cgColor]
        let grad = CGGradient(colorsSpace: cs, colors: bgColors as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: size.height), end: CGPoint(x: size.width, y: 0), options: [])

        let glow1 = CGGradient(colorsSpace: cs, colors: [
            NSColor(srgbRed: 0.22, green: 0.74, blue: 0.97, alpha: dark ? 0.24 : 0.20).cgColor,
            NSColor.clear.cgColor
        ] as CFArray, locations: [0, 1])!
        ctx.drawRadialGradient(glow1, startCenter: CGPoint(x: size.width * 0.22, y: size.height * 0.75), startRadius: 0, endCenter: CGPoint(x: size.width * 0.22, y: size.height * 0.75), endRadius: size.width * 0.42, options: [])

        let glow2 = CGGradient(colorsSpace: cs, colors: [
            NSColor(srgbRed: 0.55, green: 0.36, blue: 0.96, alpha: dark ? 0.22 : 0.16).cgColor,
            NSColor.clear.cgColor
        ] as CFArray, locations: [0, 1])!
        ctx.drawRadialGradient(glow2, startCenter: CGPoint(x: size.width * 0.80, y: size.height * 0.68), startRadius: 0, endCenter: CGPoint(x: size.width * 0.80, y: size.height * 0.68), endRadius: size.width * 0.42, options: [])
    }

    private static func drawShadowedImage(_ image: NSImage, in rect: NSRect, ctx: CGContext, shadowAlpha: CGFloat = 0.48) {
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 32, color: NSColor(white: 0, alpha: shadowAlpha).cgColor)
        image.draw(in: rect)
        ctx.restoreGState()
    }

    private static func drawText(_ text: String, at point: CGPoint, font: NSFont, color: NSColor) {
        let attr: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        NSAttributedString(string: text, attributes: attr).draw(at: point)
    }

    private static func drawTintedTrayImage(_ image: NSImage, at point: CGPoint, isDark: Bool) {
        let size = image.size
        let rect = NSRect(origin: point, size: size)
        if image.isTemplate {
            let tinted = NSImage(size: size, flipped: false) { r in
                image.draw(in: r)
                (isDark ? NSColor(white: 0.96, alpha: 1) : NSColor(white: 0.11, alpha: 1)).setFill()
                r.fill(using: .sourceAtop)
                return true
            }
            tinted.draw(in: rect)
        } else {
            NSAppearance(named: isDark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
                image.draw(in: rect)
            }
        }
    }

    private static func composeHeroBanner(
        renderer: TrayRenderer,
        disks: [PhysicalDisk],
        settings: AppSettings,
        popoverImage: NSImage,
        settingsImage: NSImage
    ) -> Data? {
        let size = NSSize(width: 1120, height: 670)
        return makeCanvas(size: size) { ctx in
            let outerPath = CGPath(roundedRect: CGRect(origin: .zero, size: size), cornerWidth: 18, cornerHeight: 18, transform: nil)
            ctx.addPath(outerPath)
            ctx.clip()

            drawMacWallpaper(ctx: ctx, size: size, dark: true)

            // Top macOS Menu Bar (34pt tall)
            let barH: CGFloat = 34
            let barY = size.height - barH
            ctx.setFillColor(NSColor(srgbRed: 0.09, green: 0.10, blue: 0.14, alpha: 0.92).cgColor)
            ctx.fill(CGRect(x: 0, y: barY, width: size.width, height: barH))
            ctx.setFillColor(NSColor(white: 1, alpha: 0.10).cgColor)
            ctx.fill(CGRect(x: 0, y: barY, width: size.width, height: 1))

            drawText("   Finder   文件   编辑   显示", at: CGPoint(x: 18, y: barY + 9), font: .systemFont(ofSize: 13, weight: .medium), color: NSColor(white: 0.94, alpha: 0.88))

            // Real TrayRenderer output in the menu bar (highlighted because Popover is open)
            var dualSettings = settings
            if disks.count >= 2 {
                dualSettings.applyPreset(.dual, monitoredCount: 2, monitoredSmartCount: 2)
            }
            let trayOut = renderer.render(monitoredDisks: Array(disks.prefix(2)), settings: dualSettings, hasCriticalAlert: false)
            let trayW = CGFloat(trayOut.width)
            let trayX = size.width - 102 - trayW
            let pillPath = CGPath(roundedRect: CGRect(x: trayX - 4, y: barY + 5, width: trayW + 8, height: 24), cornerWidth: 5, cornerHeight: 5, transform: nil)
            ctx.setFillColor(NSColor(white: 1, alpha: 0.16).cgColor)
            ctx.addPath(pillPath)
            ctx.fillPath()
            drawTintedTrayImage(trayOut.image, at: CGPoint(x: trayX, y: barY + 6), isDark: true)

            drawText("15:38", at: CGPoint(x: size.width - 62, y: barY + 9), font: .monospacedDigitSystemFont(ofSize: 13, weight: .medium), color: NSColor(white: 0.94, alpha: 0.88))

            // Left: Native Settings Window
            let setRect = NSRect(x: 56, y: 46, width: 540, height: 560)
            drawShadowedImage(settingsImage, in: setRect, ctx: ctx, shadowAlpha: 0.52)

            // Right: Native 352pt Popover floating right below Menu Bar icon
            let popRect = NSRect(x: size.width - 352 - 52, y: barY - 14 - 472, width: 352, height: 472)
            drawShadowedImage(popoverImage, in: popRect, ctx: ctx, shadowAlpha: 0.58)
        }
    }

    private static func composeMenuBarShowcase(renderer: TrayRenderer, disks: [PhysicalDisk]) -> Data? {
        let size = NSSize(width: 960, height: 340)
        return makeCanvas(size: size) { ctx in
            let outer = CGPath(roundedRect: CGRect(origin: .zero, size: size), cornerWidth: 16, cornerHeight: 16, transform: nil)
            ctx.addPath(outer)
            ctx.clip()

            drawMacWallpaper(ctx: ctx, size: size, dark: true)

            drawText("菜单栏 4 套一键预设 · 原生 CoreGraphics 定宽零抖动渲染（暗色 / 亮色自适应）", at: CGPoint(x: 28, y: size.height - 40), font: .systemFont(ofSize: 14, weight: .semibold), color: .white)

            let presets: [(TrayPreset, String)] = [
                (.minimal, "极简锚点 · ~24pt"),
                (.balanced, "轻盈核心（默认）· ~58pt"),
                (.power, "效能全览 · ~110pt"),
                (.dual, "双盘双显 · ~136pt")
            ]

            for (idx, (preset, label)) in presets.enumerated() {
                let rowY = size.height - 96 - CGFloat(idx) * 62
                drawText(label, at: CGPoint(x: 28, y: rowY + 12), font: .systemFont(ofSize: 12.5, weight: .medium), color: NSColor(white: 0.88, alpha: 0.92))

                var s = AppSettings()
                let mon = preset == .dual ? Array(disks.prefix(2)) : Array(disks.prefix(1))
                s.applyPreset(preset, monitoredCount: mon.count, monitoredSmartCount: mon.filter { $0.smart?.temperatureCelsius != nil }.count)
                let out = renderer.render(monitoredDisks: mon, settings: s, hasCriticalAlert: false)

                // Dark simulated macOS bar pill
                let darkBar = CGRect(x: 260, y: rowY + 2, width: 316, height: 36)
                let darkPath = CGPath(roundedRect: darkBar, cornerWidth: 9, cornerHeight: 9, transform: nil)
                ctx.setFillColor(NSColor(srgbRed: 0.11, green: 0.12, blue: 0.16, alpha: 0.95).cgColor)
                ctx.addPath(darkPath); ctx.fillPath()
                ctx.setStrokeColor(NSColor(white: 1, alpha: 0.14).cgColor); ctx.setLineWidth(1)
                ctx.addPath(darkPath); ctx.strokePath()
                drawText("", at: CGPoint(x: darkBar.minX + 12, y: darkBar.minY + 10), font: .systemFont(ofSize: 13), color: NSColor(white: 0.8, alpha: 0.7))
                drawTintedTrayImage(out.image, at: CGPoint(x: darkBar.maxX - 58 - CGFloat(out.width), y: darkBar.minY + 7), isDark: true)
                drawText("15:38", at: CGPoint(x: darkBar.maxX - 46, y: darkBar.minY + 11), font: .monospacedDigitSystemFont(ofSize: 12, weight: .medium), color: NSColor(white: 0.92, alpha: 0.8))

                // Light simulated macOS bar pill
                let lightBar = CGRect(x: 604, y: rowY + 2, width: 328, height: 36)
                let lightPath = CGPath(roundedRect: lightBar, cornerWidth: 9, cornerHeight: 9, transform: nil)
                ctx.setFillColor(NSColor(srgbRed: 0.95, green: 0.96, blue: 0.98, alpha: 0.96).cgColor)
                ctx.addPath(lightPath); ctx.fillPath()
                ctx.setStrokeColor(NSColor(white: 0, alpha: 0.10).cgColor); ctx.setLineWidth(1)
                ctx.addPath(lightPath); ctx.strokePath()
                drawText("", at: CGPoint(x: lightBar.minX + 12, y: lightBar.minY + 10), font: .systemFont(ofSize: 13), color: NSColor(white: 0.15, alpha: 0.75))
                drawTintedTrayImage(out.image, at: CGPoint(x: lightBar.maxX - 58 - CGFloat(out.width), y: lightBar.minY + 7), isDark: false)
                drawText("15:38", at: CGPoint(x: lightBar.maxX - 46, y: lightBar.minY + 11), font: .monospacedDigitSystemFont(ofSize: 12, weight: .medium), color: NSColor(white: 0.12, alpha: 0.82))
            }
        }
    }

    private static func composeSideBySide(
        leftImage: NSImage,
        leftTitle: String,
        rightImage: NSImage,
        rightTitle: String,
        canvasSize: NSSize
    ) -> Data? {
        return makeCanvas(size: canvasSize) { ctx in
            let outer = CGPath(roundedRect: CGRect(origin: .zero, size: canvasSize), cornerWidth: 16, cornerHeight: 16, transform: nil)
            ctx.addPath(outer); ctx.clip()

            // Left half dark wallpaper, right half light wallpaper
            ctx.saveGState()
            ctx.clip(to: CGRect(x: 0, y: 0, width: canvasSize.width / 2, height: canvasSize.height))
            drawMacWallpaper(ctx: ctx, size: canvasSize, dark: true)
            ctx.restoreGState()

            ctx.saveGState()
            ctx.clip(to: CGRect(x: canvasSize.width / 2, y: 0, width: canvasSize.width / 2, height: canvasSize.height))
            drawMacWallpaper(ctx: ctx, size: canvasSize, dark: false)
            ctx.restoreGState()

            drawText(leftTitle, at: CGPoint(x: 42, y: canvasSize.height - 34), font: .systemFont(ofSize: 13, weight: .semibold), color: .white)
            drawText(rightTitle, at: CGPoint(x: canvasSize.width / 2 + 42, y: canvasSize.height - 34), font: .systemFont(ofSize: 13, weight: .semibold), color: NSColor(white: 0.12, alpha: 1))

            drawShadowedImage(leftImage, in: NSRect(x: 39, y: 26, width: 352, height: 472), ctx: ctx, shadowAlpha: 0.55)
            drawShadowedImage(rightImage, in: NSRect(x: canvasSize.width / 2 + 39, y: 26, width: 352, height: 472), ctx: ctx, shadowAlpha: 0.22)
        }
    }

    private static func composeSettingsShowcase(menuBarImg: NSImage, disksImg: NSImage) -> Data? {
        let size = NSSize(width: 1160, height: 630)
        return makeCanvas(size: size) { ctx in
            let outer = CGPath(roundedRect: CGRect(origin: .zero, size: size), cornerWidth: 16, cornerHeight: 16, transform: nil)
            ctx.addPath(outer); ctx.clip()
            drawMacWallpaper(ctx: ctx, size: size, dark: true)

            drawText("菜单栏配置（实时预览 + 刘海安全尺 + 4 预设）", at: CGPoint(x: 32, y: size.height - 34), font: .systemFont(ofSize: 13, weight: .semibold), color: .white)
            drawText("磁盘白名单管理（勾选控制菜单栏显示 + 短标定制）", at: CGPoint(x: 594, y: size.height - 34), font: .systemFont(ofSize: 13, weight: .semibold), color: .white)

            drawShadowedImage(menuBarImg, in: NSRect(x: 30, y: 24, width: 540, height: 560), ctx: ctx, shadowAlpha: 0.50)
            drawShadowedImage(disksImg, in: NSRect(x: 590, y: 124, width: 540, height: 460), ctx: ctx, shadowAlpha: 0.50)
        }
    }
}
