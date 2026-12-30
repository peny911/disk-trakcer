#!/usr/bin/env swift
import AppKit
import CoreGraphics

// Generates a crisp Apple HIG squircle AppIcon.icns for DiskTracker via CoreGraphics + iconutil
let outputPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Resources/AppIcon.icns"
let fm = FileManager.default
let tmpIconset = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("DiskTracker-\(UUID().uuidString).iconset", isDirectory: true)
try fm.createDirectory(at: tmpIconset, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: tmpIconset) }

func drawAppIcon(size: Int) -> Data? {
    let s = CGFloat(size)
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: size,
        pixelsHigh: size,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    rep.size = NSSize(width: s, height: s)

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    guard let ctx = NSGraphicsContext.current?.cgContext else { return nil }

    let cs = CGColorSpaceCreateDeviceRGB()

    // 1. macOS squircle background with deep midnight-to-indigo gradient
    let inset = s * 0.08
    let iconRect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let cornerR = iconRect.width * 0.225
    let bgPath = CGPath(roundedRect: iconRect, cornerWidth: cornerR, cornerHeight: cornerR, transform: nil)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.02), blur: s * 0.04, color: NSColor(white: 0, alpha: 0.35).cgColor)
    ctx.setFillColor(NSColor(srgbRed: 0.09, green: 0.12, blue: 0.22, alpha: 1.0).cgColor)
    ctx.addPath(bgPath)
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(bgPath)
    ctx.clip()

    let bgGrad = CGGradient(
        colorsSpace: cs,
        colors: [
            NSColor(srgbRed: 0.14, green: 0.22, blue: 0.42, alpha: 1.0).cgColor,
            NSColor(srgbRed: 0.07, green: 0.10, blue: 0.19, alpha: 1.0).cgColor
        ] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawLinearGradient(bgGrad, start: CGPoint(x: s * 0.2, y: s * 0.92), end: CGPoint(x: s * 0.8, y: s * 0.08), options: [])

    // Subtle top ambient highlight
    let glowGrad = CGGradient(
        colorsSpace: cs,
        colors: [
            NSColor(srgbRed: 0.25, green: 0.65, blue: 1.0, alpha: 0.30).cgColor,
            NSColor(srgbRed: 0.25, green: 0.65, blue: 1.0, alpha: 0.0).cgColor
        ] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawRadialGradient(glowGrad, startCenter: CGPoint(x: s * 0.5, y: s * 0.78), startRadius: 0, endCenter: CGPoint(x: s * 0.5, y: s * 0.78), endRadius: s * 0.55, options: [])

    // 2. Central sleek disk space ring (Pie/Donut motif)
    let center = CGPoint(x: s * 0.5, y: s * 0.54)
    let ringR = s * 0.24
    let ringW = s * 0.068

    // Track ring
    ctx.setStrokeColor(NSColor(white: 1.0, alpha: 0.14).cgColor)
    ctx.setLineWidth(ringW)
    ctx.addArc(center: center, radius: ringR, startAngle: 0, endAngle: .pi * 2, clockwise: false)
    ctx.strokePath()

    // Active blue arc (66% sweep clockwise from 12 o'clock)
    ctx.setStrokeColor(NSColor(srgbRed: 0.18, green: 0.64, blue: 1.0, alpha: 1.0).cgColor)
    ctx.setLineWidth(ringW)
    ctx.setLineCap(.round)
    ctx.addArc(center: center, radius: ringR, startAngle: .pi / 2, endAngle: .pi / 2 - (.pi * 2 * 0.64), clockwise: true)
    ctx.strokePath()

    // Subtle inner thermal curve inside the ring
    let curve = CGMutablePath()
    curve.move(to: CGPoint(x: center.x - ringR * 0.55, y: center.y - ringR * 0.18))
    curve.addCurve(
        to: CGPoint(x: center.x + ringR * 0.05, y: center.y + ringR * 0.18),
        control1: CGPoint(x: center.x - ringR * 0.30, y: center.y - ringR * 0.22),
        control2: CGPoint(x: center.x - ringR * 0.15, y: center.y + ringR * 0.22)
    )
    curve.addCurve(
        to: CGPoint(x: center.x + ringR * 0.58, y: center.y + ringR * 0.06),
        control1: CGPoint(x: center.x + ringR * 0.28, y: center.y + ringR * 0.12),
        control2: CGPoint(x: center.x + ringR * 0.42, y: center.y - ringR * 0.04)
    )
    ctx.setStrokeColor(NSColor(srgbRed: 0.35, green: 0.90, blue: 0.72, alpha: 1.0).cgColor)
    ctx.setLineWidth(s * 0.028)
    ctx.setLineCap(.round)
    ctx.addPath(curve)
    ctx.strokePath()

    // Glowing terminal dot on curve
    ctx.setFillColor(NSColor(srgbRed: 0.40, green: 0.96, blue: 0.78, alpha: 1.0).cgColor)
    ctx.addArc(center: CGPoint(x: center.x + ringR * 0.58, y: center.y + ringR * 0.06), radius: s * 0.026, startAngle: 0, endAngle: .pi * 2, clockwise: false)
    ctx.fillPath()

    // 3. Bottom drive tray bar silhouette
    let trayW = s * 0.52
    let trayH = s * 0.115
    let trayRect = CGRect(x: (s - trayW) / 2, y: s * 0.165, width: trayW, height: trayH)
    let trayPath = CGPath(roundedRect: trayRect, cornerWidth: trayH * 0.36, cornerHeight: trayH * 0.36, transform: nil)
    ctx.setFillColor(NSColor(white: 1.0, alpha: 0.12).cgColor)
    ctx.addPath(trayPath)
    ctx.fillPath()
    ctx.setStrokeColor(NSColor(white: 1.0, alpha: 0.22).cgColor)
    ctx.setLineWidth(max(1.0, s * 0.008))
    ctx.addPath(trayPath)
    ctx.strokePath()

    // LED indicator dot on drive tray
    ctx.setFillColor(NSColor(srgbRed: 0.30, green: 0.85, blue: 0.45, alpha: 1.0).cgColor)
    ctx.addArc(center: CGPoint(x: trayRect.minX + trayH * 0.55, y: trayRect.midY), radius: trayH * 0.18, startAngle: 0, endAngle: .pi * 2, clockwise: false)
    ctx.fillPath()

    // Slot line on drive tray
    ctx.setStrokeColor(NSColor(white: 1.0, alpha: 0.45).cgColor)
    ctx.setLineWidth(max(1.5, trayH * 0.16))
    ctx.setLineCap(.round)
    ctx.move(to: CGPoint(x: trayRect.minX + trayH * 1.15, y: trayRect.midY))
    ctx.addLine(to: CGPoint(x: trayRect.maxX - trayH * 0.48, y: trayRect.midY))
    ctx.strokePath()

    // Inner glass rim stroke
    ctx.setStrokeColor(NSColor(white: 1.0, alpha: 0.18).cgColor)
    ctx.setLineWidth(max(1.0, s * 0.012))
    ctx.addPath(bgPath)
    ctx.strokePath()

    ctx.restoreGState()
    NSGraphicsContext.restoreGraphicsState()

    return rep.representation(using: .png, properties: [:])
}

let sizes: [(Int, String)] = [
    (16, "icon_16x16.png"),
    (32, "icon_16x16@2x.png"),
    (32, "icon_32x32.png"),
    (64, "icon_32x32@2x.png"),
    (128, "icon_128x128.png"),
    (256, "icon_128x128@2x.png"),
    (256, "icon_256x256.png"),
    (512, "icon_256x256@2x.png"),
    (512, "icon_512x512.png"),
    (1024, "icon_512x512@2x.png")
]

for (px, filename) in sizes {
    if let data = drawAppIcon(size: px) {
        try data.write(to: tmpIconset.appendingPathComponent(filename))
    }
}

let outURL = URL(fileURLWithPath: outputPath)
try fm.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)

let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
proc.arguments = ["-c", "icns", tmpIconset.path, "-o", outURL.path]
try proc.run()
proc.waitUntilExit()

guard proc.terminationStatus == 0 else {
    fputs("iconutil failed with exit code \(proc.terminationStatus)\n", stderr)
    exit(1)
}
print("Generated AppIcon.icns at \(outURL.path)")
