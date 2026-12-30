import AppKit
import DiskTrackerCore

/// Pure CoreGraphics menu bar renderer using `NSImage(size:flipped:drawingHandler:)`.
/// - Guarantees deterministic integer fixed width (zero pixel jitter on adjacent menu bar items)
/// - Uses `isTemplate = true` in normal monochrome mode for native macOS vibrancy / Liquid Glass
/// - Switches to `isTemplate = false` with `NSAppearance.currentDrawing()` when semantic alert colors are active
/// - Uses `.evenOdd` vector cutout (never `.clear`) so alert icons never punch holes through menu bar glass
public final class TrayRenderer {

    public struct RenderOutput {
        public let image: NSImage
        public let fingerprint: String
        public let width: Int
    }

    private enum SemanticTint {
        case normal, warning, error
        var code: String {
            switch self {
            case .normal: return "n"
            case .warning: return "w"
            case .error: return "e"
            }
        }
    }

    private enum TempDrawMode {
        case none
        case single(text: String, tint: SemanticTint)
        case tagged(tag: String, text: String, tint: SemanticTint)
        case dual(tag0: String, text0: String, tint0: SemanticTint, tag1: String, text1: String, tint1: SemanticTint)

        var fp: String {
            switch self {
            case .none:
                return "none"
            case .single(let text, let tint):
                return "s:\(text):\(tint.code)"
            case .tagged(let tag, let text, let tint):
                return "t:\(tag):\(text):\(tint.code)"
            case .dual(let t0, let v0, let c0, let t1, let v1, let c1):
                return "d:\(t0):\(v0):\(c0.code):\(t1):\(v1):\(c1.code)"
            }
        }
    }

    public init() {}

    public func render(
        monitoredDisks: [PhysicalDisk],
        settings: AppSettings,
        hasCriticalAlert: Bool
    ) -> RenderOutput {
        let monitoredSmart = monitoredDisks.filter { $0.smart?.temperatureCelsius != nil }
        let widthInt = settings.estimatedMenuBarWidth(
            monitoredCount: monitoredDisks.count,
            monitoredSmartCount: monitoredSmart.count,
            hasCriticalAlert: hasCriticalAlert
        )
        let size = NSSize(width: CGFloat(widthInt), height: 22.0)

        let primary = monitoredDisks.first
        let secondary = monitoredDisks.count >= 2 ? monitoredDisks[1] : nil

        // 1. Space values (with independent primary & secondary warning tints!)
        var spaceUsage0: Double = 0
        var spaceUsage1: Double? = nil
        var spaceText: String = ""
        var spaceTint0: SemanticTint = .normal
        var spaceTint1: SemanticTint = .normal
        let showPie = !monitoredDisks.isEmpty && settings.showSpacePie
        let useDualSpace = settings.spaceStyle == .dualBar && monitoredDisks.count >= 2
        let effectivePieStyle: TraySpaceStyle = useDualSpace ? .dualBar : (settings.spaceStyle == .dualBar ? .filled : settings.spaceStyle)

        if showPie, let p = primary {
            spaceUsage0 = p.space.usedFraction(alignWithFinder: settings.alignSpaceWithFinder)
            spaceTint0 = tintForUsage(spaceUsage0)

            if useDualSpace, let s = secondary {
                let u1 = s.space.usedFraction(alignWithFinder: settings.alignSpaceWithFinder)
                spaceUsage1 = u1
                spaceTint1 = tintForUsage(u1)
            } else {
                switch settings.spaceTextMode {
                case .none: spaceText = ""
                case .free:
                    let avail = p.space.availableBytes(alignWithFinder: settings.alignSpaceWithFinder)
                    spaceText = ByteFormatter.formatCompactCapacity(avail, binary: settings.useBinaryUnits)
                case .percent:
                    spaceText = "\(Int(round(spaceUsage0 * 100)))%"
                }
            }
        }

        // 2. Temperature values
        var tempDraw: TempDrawMode = .none
        if !monitoredSmart.isEmpty && settings.showTemperature {
            if settings.tempMode == .dual && monitoredSmart.count >= 2 {
                let d0 = monitoredSmart[0]
                let d1 = monitoredSmart[1]
                let t0 = d0.smart?.temperatureCelsius ?? 0
                let t1 = d1.smart?.temperatureCelsius ?? 0
                tempDraw = .dual(
                    tag0: settings.shortTag(for: d0),
                    text0: ByteFormatter.formatTemperature(t0, useFahrenheit: settings.useFahrenheit, includeUnit: false),
                    tint0: tintForTemperature(t0, disk: d0, settings: settings),
                    tag1: settings.shortTag(for: d1),
                    text1: ByteFormatter.formatTemperature(t1, useFahrenheit: settings.useFahrenheit, includeUnit: false),
                    tint1: tintForTemperature(t1, disk: d1, settings: settings)
                )
            } else {
                let target: PhysicalDisk
                if settings.tempMode == .hottest {
                    target = monitoredSmart.max(by: { ($0.smart?.temperatureCelsius ?? -999) < ($1.smart?.temperatureCelsius ?? -999) }) ?? monitoredSmart[0]
                } else {
                    target = monitoredSmart.first(where: { $0.isBootDisk }) ?? monitoredSmart[0]
                }
                if let celsius = target.smart?.temperatureCelsius {
                    let text = ByteFormatter.formatTemperature(celsius, useFahrenheit: settings.useFahrenheit, includeUnit: false)
                    let tint = tintForTemperature(celsius, disk: target, settings: settings)
                    if monitoredSmart.count > 1 && target.id != monitoredSmart[0].id {
                        tempDraw = .tagged(tag: settings.shortTag(for: target), text: text, tint: tint)
                    } else {
                        tempDraw = .single(text: text, tint: tint)
                    }
                }
            }
        }

        // 3. Read / Write Speed values
        let showIO = !monitoredDisks.isEmpty && settings.showReadWrite
        var readText = "0K"
        var readIdle = true
        var writeText = "0K"
        var writeIdle = true
        if showIO {
            let totalRead = monitoredDisks.reduce(0.0) { $0 + $1.io.smoothedReadBytesPerSec }
            let totalWrite = monitoredDisks.reduce(0.0) { $0 + $1.io.smoothedWriteBytesPerSec }
            let rFmt = ByteFormatter.formatMenuBarSpeed(totalRead)
            let wFmt = ByteFormatter.formatMenuBarSpeed(totalWrite)
            readText = rFmt.text
            readIdle = rFmt.isIdle
            writeText = wFmt.text
            writeIdle = wFmt.isIdle
        }

        var needsColor = hasCriticalAlert || spaceTint0 != .normal || spaceTint1 != .normal
        switch tempDraw {
        case .single(_, let t), .tagged(_, _, let t):
            if t != .normal { needsColor = true }
        case .dual(_, _, let t0, _, _, let t1):
            if t0 != .normal || t1 != .normal { needsColor = true }
        case .none:
            break
        }

        let hasAnyModule = showPie || (tempDraw.fp != "none") || showIO || hasCriticalAlert
        let singleTempW: CGFloat = settings.useFahrenheit ? 32.0 : 26.0
        let dualTempW: CGFloat = settings.useFahrenheit ? 54.0 : 48.0

        // Zero-reflection deterministic fingerprint covering every rendered dimension
        let fp = "w:\(widthInt)|any:\(hasAnyModule)|col:\(needsColor)|pie:\(showPie ? "\(effectivePieStyle.rawValue)-\(Int(round(spaceUsage0 * 100)))-\(Int(round((spaceUsage1 ?? -1) * 100)))-\(spaceText)-\(spaceTint0.code)\(spaceTint1.code)" : "off")|temp:\(tempDraw.fp)|io:\(showIO ? "\(readText)-\(readIdle)-\(writeText)-\(writeIdle)" : "off")|crit:\(hasCriticalAlert)"

        let image = NSImage(size: size, flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let isDark = Self.isCurrentDrawingDark()
            let baseColor = Self.resolveColor(.normal, isDark: isDark, isTemplate: !needsColor)

            var x: CGFloat = 4.0
            var drawnAny = false

            // 1. Space Pie / Donut / Dual Bars
            if showPie {
                let col0 = Self.resolveColor(spaceTint0, isDark: isDark, isTemplate: !needsColor)
                let col1 = Self.resolveColor(spaceTint1, isDark: isDark, isTemplate: !needsColor)
                switch effectivePieStyle {
                case .filled:
                    Self.drawFilledPie(ctx: ctx, origin: CGPoint(x: x, y: 3.0), usage: spaceUsage0, color: col0)
                    x += 16.0
                case .donut:
                    Self.drawDonutPie(ctx: ctx, origin: CGPoint(x: x, y: 3.0), usage: spaceUsage0, color: col0)
                    x += 16.0
                case .dualBar:
                    Self.drawDualSpaceBars(
                        ctx: ctx,
                        origin: CGPoint(x: x, y: 3.0),
                        usage0: spaceUsage0,
                        usage1: spaceUsage1 ?? 0,
                        color0: col0,
                        color1: col1
                    )
                    x += 20.0
                }

                if !spaceText.isEmpty && effectivePieStyle != .dualBar {
                    x += 3.0
                    let textW: CGFloat = settings.spaceTextMode == .free ? 34.0 : 26.0
                    Self.drawSingleLineText(
                        spaceText,
                        in: CGRect(x: x, y: 0, width: textW, height: rect.height),
                        font: .monospacedDigitSystemFont(ofSize: 11.0, weight: .medium),
                        color: col0,
                        alignment: .left
                    )
                    x += textW
                }
                drawnAny = true
            }

            // 2. Temperature
            switch tempDraw {
            case .none:
                break
            case .single(let text, let tint):
                if drawnAny { x += 8.0 }
                let col = Self.resolveColor(tint, isDark: isDark, isTemplate: !needsColor)
                Self.drawSingleLineText(
                    text,
                    in: CGRect(x: x, y: 0, width: singleTempW, height: rect.height),
                    font: .monospacedDigitSystemFont(ofSize: 12.0, weight: .medium),
                    color: col,
                    alignment: drawnAny ? .right : .center
                )
                x += singleTempW
                drawnAny = true
            case .tagged(let tag, let text, let tint):
                if drawnAny { x += 8.0 }
                let col = Self.resolveColor(tint, isDark: isDark, isTemplate: !needsColor)
                Self.drawSingleLineText(
                    tag,
                    in: CGRect(x: x, y: 12.5, width: singleTempW, height: 8.5),
                    font: .systemFont(ofSize: 7.0, weight: .medium),
                    color: col.withAlphaComponent(0.65),
                    alignment: .center,
                    kern: 0.3
                )
                Self.drawSingleLineText(
                    text,
                    in: CGRect(x: x, y: 1.0, width: singleTempW, height: 11.0),
                    font: .monospacedDigitSystemFont(ofSize: 10.0, weight: .semibold),
                    color: col,
                    alignment: .center
                )
                x += singleTempW
                drawnAny = true
            case .dual(let tag0, let text0, let tint0, let tag1, let text1, let tint1):
                if drawnAny { x += 8.0 }
                let col0 = Self.resolveColor(tint0, isDark: isDark, isTemplate: !needsColor)
                let col1 = Self.resolveColor(tint1, isDark: isDark, isTemplate: !needsColor)
                Self.drawLabeledRow(
                    tag: tag0,
                    value: text0,
                    rect: CGRect(x: x, y: 11.0, width: dualTempW, height: 10.0),
                    tagWidth: 21.0,
                    tagColor: col0.withAlphaComponent(0.62),
                    valueColor: col0,
                    valueFontSize: 9.0
                )
                Self.drawLabeledRow(
                    tag: tag1,
                    value: text1,
                    rect: CGRect(x: x, y: 1.0, width: dualTempW, height: 10.0),
                    tagWidth: 21.0,
                    tagColor: col1.withAlphaComponent(0.72),
                    valueColor: col1,
                    valueFontSize: 9.0
                )
                x += dualTempW
                drawnAny = true
            }

            // 3. Read / Write Speed (R / W stacked dual-line with idle deadzone dimming)
            if showIO {
                if drawnAny { x += 8.0 }
                let rAlpha: CGFloat = readIdle ? 0.38 : 1.0
                let wAlpha: CGFloat = writeIdle ? 0.38 : 1.0
                Self.drawLabeledRow(
                    tag: "R",
                    value: readText,
                    rect: CGRect(x: x, y: 11.0, width: 44.0, height: 10.0),
                    tagWidth: 10.0,
                    tagColor: baseColor.withAlphaComponent(0.62 * rAlpha),
                    valueColor: baseColor.withAlphaComponent(rAlpha),
                    valueFontSize: 9.0
                )
                Self.drawLabeledRow(
                    tag: "W",
                    value: writeText,
                    rect: CGRect(x: x, y: 1.0, width: 44.0, height: 10.0),
                    tagWidth: 10.0,
                    tagColor: baseColor.withAlphaComponent(0.62 * wAlpha),
                    valueColor: baseColor.withAlphaComponent(wAlpha),
                    valueFontSize: 9.0
                )
                x += 44.0
                drawnAny = true
            }

            // 4. Alert-only critical warning triangle (safe even-odd cutout — never punches through menu bar glass!)
            if hasCriticalAlert {
                if drawnAny { x += 8.0 }
                let errCol = Self.resolveColor(.error, isDark: isDark, isTemplate: false)
                Self.drawWarningTriangle(ctx: ctx, origin: CGPoint(x: x, y: 5.0), color: errCol)
                x += 12.0
                drawnAny = true
            }

            // 5. Minimalist Anchor Drive Glyph when 0 modules/disks enabled
            if !drawnAny {
                Self.drawAnchorDriveIcon(ctx: ctx, origin: CGPoint(x: 4.0, y: 5.0), color: baseColor)
            }

            return true
        }

        image.isTemplate = !needsColor
        return RenderOutput(image: image, fingerprint: fp, width: widthInt)
    }

    // MARK: - Helpers & Drawing Primitives

    private func tintForUsage(_ usage: Double) -> SemanticTint {
        if usage > 0.92 { return .error }
        if usage > 0.85 { return .warning }
        return .normal
    }

    private func tintForTemperature(_ celsius: Int, disk: PhysicalDisk, settings: AppSettings) -> SemanticTint {
        let (warn, alert) = settings.tempThresholds(for: disk)
        if celsius >= alert { return .error }
        if celsius >= warn { return .warning }
        return .normal
    }

    private static func isCurrentDrawingDark() -> Bool {
        let match = NSAppearance.currentDrawing().bestMatch(from: [.darkAqua, .aqua])
        return match == .darkAqua
    }

    private static func resolveColor(_ tint: SemanticTint, isDark: Bool, isTemplate: Bool) -> NSColor {
        if isTemplate {
            return .black
        }
        switch tint {
        case .normal:
            return isDark ? NSColor(srgbRed: 0.96, green: 0.96, blue: 0.97, alpha: 1.0)
                          : NSColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 1.0)
        case .warning:
            return isDark ? NSColor(srgbRed: 1.0, green: 0.70, blue: 0.25, alpha: 1.0)    // #FFB340
                          : NSColor(srgbRed: 0.76, green: 0.43, blue: 0.0, alpha: 1.0)     // #C26D00
        case .error:
            return isDark ? NSColor(srgbRed: 1.0, green: 0.27, blue: 0.23, alpha: 1.0)     // #FF453A
                          : NSColor(srgbRed: 0.84, green: 0.0, blue: 0.08, alpha: 1.0)     // #D70015
        }
    }

    /// 16x16pt crisp filled pie: 1.5pt pixel-aligned ring @ 85% alpha, 1pt inner gap, 348 deg cap for 96%..99.9%
    private static func drawFilledPie(ctx: CGContext, origin: CGPoint, usage: Double, color: NSColor) {
        let center = CGPoint(x: origin.x + 8.0, y: origin.y + 8.0)
        let ringRadius: CGFloat = 6.75
        let pieRadius: CGFloat = 5.0

        ctx.saveGState()
        ctx.setStrokeColor(color.withAlphaComponent(0.85).cgColor)
        ctx.setLineWidth(1.5)
        ctx.addArc(center: center, radius: ringRadius, startAngle: 0, endAngle: .pi * 2, clockwise: false)
        ctx.strokePath()

        let clamped: Double
        if usage >= 0.96 && usage < 0.999 {
            clamped = 348.0 / 360.0
        } else {
            clamped = min(1.0, max(0.0, usage))
        }

        if clamped > 0.005 {
            let startAngle = CGFloat.pi / 2.0
            let endAngle = startAngle - CGFloat(clamped * 2.0 * .pi)
            ctx.setFillColor(color.cgColor)
            ctx.move(to: center)
            ctx.addArc(center: center, radius: pieRadius, startAngle: startAngle, endAngle: endAngle, clockwise: true)
            ctx.closePath()
            ctx.fillPath()
        }
        ctx.restoreGState()
    }

    /// 16x16pt donut ring: 2.25pt stroke, 22% track, caps angle at 345 deg >=92% so gap stays visible
    private static func drawDonutPie(ctx: CGContext, origin: CGPoint, usage: Double, color: NSColor) {
        let center = CGPoint(x: origin.x + 8.0, y: origin.y + 8.0)
        let radius: CGFloat = 6.0

        ctx.saveGState()
        ctx.setLineWidth(2.25)
        ctx.setStrokeColor(color.withAlphaComponent(0.22).cgColor)
        ctx.addArc(center: center, radius: radius, startAngle: 0, endAngle: .pi * 2, clockwise: false)
        ctx.strokePath()

        let clamped: Double = (usage >= 0.92 && usage < 0.999) ? (345.0 / 360.0) : min(1.0, max(0.0, usage))
        if clamped > 0.005 {
            let startAngle = CGFloat.pi / 2.0
            let endAngle = startAngle - CGFloat(clamped * 2.0 * .pi)
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineCap(usage >= 0.92 ? .butt : .round)
            ctx.addArc(center: center, radius: radius, startAngle: startAngle, endAngle: endAngle, clockwise: true)
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    /// 20x16pt stacked dual-disk capsule bars with independent primary & secondary semantic colors
    private static func drawDualSpaceBars(
        ctx: CGContext,
        origin: CGPoint,
        usage0: Double,
        usage1: Double,
        color0: NSColor,
        color1: NSColor
    ) {
        let barW: CGFloat = 19.0
        let barH: CGFloat = 4.5
        let x = origin.x + 0.5
        let topY = origin.y + 9.25
        let botY = origin.y + 2.25

        func drawBar(y: CGFloat, usage: Double, color: NSColor, fillAlpha: CGFloat) {
            let trackPath = CGPath(roundedRect: CGRect(x: x, y: y, width: barW, height: barH), cornerWidth: 2.2, cornerHeight: 2.2, transform: nil)
            ctx.setFillColor(color.withAlphaComponent(0.22).cgColor)
            ctx.addPath(trackPath)
            ctx.fillPath()

            let fillW = max(2.5, barW * CGFloat(min(1.0, max(0.0, usage))))
            let fillPath = CGPath(roundedRect: CGRect(x: x, y: y, width: fillW, height: barH), cornerWidth: 2.2, cornerHeight: 2.2, transform: nil)
            ctx.setFillColor(color.withAlphaComponent(fillAlpha).cgColor)
            ctx.addPath(fillPath)
            ctx.fillPath()
        }

        ctx.saveGState()
        drawBar(y: topY, usage: usage0, color: color0, fillAlpha: 1.0)
        drawBar(y: botY, usage: usage1, color: color1, fillAlpha: 0.85)
        ctx.restoreGState()
    }

    /// Minimalist 16x12pt drive silhouette anchor
    private static func drawAnchorDriveIcon(ctx: CGContext, origin: CGPoint, color: NSColor) {
        ctx.saveGState()
        let rect = CGRect(x: origin.x + 1.0, y: origin.y + 1.0, width: 14.0, height: 10.0)
        let path = CGPath(roundedRect: rect, cornerWidth: 2.4, cornerHeight: 2.4, transform: nil)
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(1.5)
        ctx.addPath(path)
        ctx.strokePath()

        ctx.setFillColor(color.cgColor)
        ctx.addArc(center: CGPoint(x: origin.x + 4.8, y: origin.y + 6.0), radius: 1.15, startAngle: 0, endAngle: .pi * 2, clockwise: false)
        ctx.fillPath()

        ctx.setLineCap(.round)
        ctx.move(to: CGPoint(x: origin.x + 7.8, y: origin.y + 6.0))
        ctx.addLine(to: CGPoint(x: origin.x + 12.2, y: origin.y + 6.0))
        ctx.strokePath()
        ctx.restoreGState()
    }

    /// 12x12pt alert-only warning triangle using even-odd cutout (safe on non-offscreen WindowServer contexts!)
    private static func drawWarningTriangle(ctx: CGContext, origin: CGPoint, color: NSColor) {
        ctx.saveGState()
        let path = CGMutablePath()
        // Outer triangle
        path.move(to: CGPoint(x: origin.x + 6.0, y: origin.y + 11.2))
        path.addLine(to: CGPoint(x: origin.x + 11.6, y: origin.y + 1.2))
        path.addLine(to: CGPoint(x: origin.x + 0.4, y: origin.y + 1.2))
        path.closeSubpath()

        // Inner exclamation stem (cutout via even-odd fill)
        path.addRoundedRect(
            in: CGRect(x: origin.x + 5.3, y: origin.y + 4.6, width: 1.4, height: 3.6),
            cornerWidth: 0.7,
            cornerHeight: 0.7
        )
        // Inner exclamation dot (cutout via even-odd fill)
        path.addEllipse(in: CGRect(x: origin.x + 5.2, y: origin.y + 2.3, width: 1.6, height: 1.6))

        ctx.setFillColor(color.cgColor)
        ctx.addPath(path)
        ctx.fillPath(using: .evenOdd)
        ctx.restoreGState()
    }

    private static func drawSingleLineText(
        _ text: String,
        in rect: CGRect,
        font: NSFont,
        color: NSColor,
        alignment: NSTextAlignment,
        kern: CGFloat = 0
    ) {
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.lineBreakMode = .byClipping

        var attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: style
        ]
        if kern != 0 {
            attrs[.kern] = kern
        }

        let str = NSAttributedString(string: text, attributes: attrs)
        let measured = str.size()
        let drawY = rect.origin.y + (rect.height - measured.height) / 2.0
        str.draw(in: CGRect(x: rect.origin.x, y: drawY, width: rect.width, height: measured.height))
    }

    private static func drawLabeledRow(
        tag: String,
        value: String,
        rect: CGRect,
        tagWidth: CGFloat,
        tagColor: NSColor,
        valueColor: NSColor,
        valueFontSize: CGFloat
    ) {
        drawSingleLineText(
            tag,
            in: CGRect(x: rect.origin.x, y: rect.origin.y, width: tagWidth, height: rect.height),
            font: .systemFont(ofSize: 7.5, weight: .bold),
            color: tagColor,
            alignment: .left
        )
        drawSingleLineText(
            value,
            in: CGRect(x: rect.origin.x + tagWidth, y: rect.origin.y, width: rect.width - tagWidth, height: rect.height),
            font: .monospacedDigitSystemFont(ofSize: valueFontSize, weight: .semibold),
            color: valueColor,
            alignment: .right
        )
    }
}
