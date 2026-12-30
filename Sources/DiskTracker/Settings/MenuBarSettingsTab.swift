import SwiftUI
import AppKit
import DiskTrackerCore

/// Tab 1: Menu Bar configuration with Sticky Live Preview (pinned above ScrollView),
/// accurately scaled Notch Safety Width Ruler, 4 One-Click Presets (auto-disabling Dual-Disk when <2 disks checked),
/// and safe Picker bindings when an external 2nd disk is temporarily unplugged.
public struct MenuBarSettingsTab: View {
    @Bindable public var engine: DiskMonitorEngine

    @ViewState private var previewDark = true
    private let renderer = TrayRenderer()

    private var monitoredDisks: [PhysicalDisk] { engine.monitoredMenuBarDisks }
    private var monitoredSmartDisks: [PhysicalDisk] { engine.monitoredMenuBarSmartDisks }
    private var canDualSpace: Bool { monitoredDisks.count >= 2 }
    private var canDualTemp: Bool { monitoredSmartDisks.count >= 2 }

    private var estimatedWidth: Int {
        engine.settings.estimatedMenuBarWidth(
            monitoredCount: monitoredDisks.count,
            monitoredSmartCount: monitoredSmartDisks.count,
            hasCriticalAlert: engine.hasAnyCriticalAlert
        )
    }

    private var widthTier: NotchWidthTier {
        AppSettings.notchTier(forWidth: estimatedWidth)
    }

    private var tierColor: Color {
        switch widthTier {
        case .optimal: return .green
        case .comfortable: return .accentColor
        case .crowded: return .orange
        case .overflow: return .red
        }
    }

    public var body: some View {
        VStack(spacing: 0) {
            // 1. Sticky Live Menu Bar Preview Theater + Notch Safety Width Ruler (stays visible while scrolling!)
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("菜单栏实时预览")
                        .font(.system(size: 12, weight: .semibold))
                    Spacer()
                    Picker("", selection: $previewDark) {
                        Text("暗色栏").tag(true)
                        Text("亮色栏").tag(false)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 120)
                    .controlSize(.small)
                }

                // Simulated macOS bar showing live CoreGraphics rendered status image at exact width
                HStack {
                    HStack(spacing: 10) {
                        Text("").font(.system(size: 13, weight: .semibold))
                        Text("Finder").font(.system(size: 11.5, weight: .semibold))
                    }
                    .opacity(0.82)

                    Spacer()

                    TrayPreviewImageView(
                        renderer: renderer,
                        monitoredDisks: monitoredDisks,
                        settings: engine.settings,
                        hasCriticalAlert: engine.hasAnyCriticalAlert,
                        isDark: previewDark
                    )
                    .frame(width: CGFloat(estimatedWidth), height: 22)

                    HStack(spacing: 8) {
                        Image(systemName: "wifi").font(.system(size: 11))
                        Text("15:38").font(.system(size: 11.5, weight: .medium)).monospacedDigit()
                    }
                    .opacity(0.82)
                }
                .foregroundStyle(previewDark ? Color.white : Color.black)
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(previewDark ? Color(white: 0.13) : Color(white: 0.94))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(Color.primary.opacity(0.12), lineWidth: 1)
                )

                // Proportionally accurate Notch Width Safety Ruler (0 .. 160pt)
                VStack(spacing: 5) {
                    HStack {
                        Text("刘海屏宽度安全尺")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("~\(estimatedWidth) pt · \(widthTier.label)")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(tierColor)
                    }

                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.primary.opacity(0.10))
                            Capsule()
                                .fill(tierColor)
                                .frame(width: geo.size.width * min(1.0, CGFloat(estimatedWidth) / 160.0))
                            // Exact proportional threshold ticks at 65pt, 100pt, 140pt
                            ForEach([65.0, 100.0, 140.0], id: \.self) { mark in
                                Rectangle()
                                    .fill(Color.primary.opacity(0.25))
                                    .frame(width: 1, height: 6)
                                    .offset(x: geo.size.width * (mark / 160.0))
                            }
                        }
                    }
                    .frame(height: 6)

                    GeometryReader { geo in
                        ZStack(alignment: .topLeading) {
                            Text("0pt").offset(x: 0)
                            Text("65pt").offset(x: geo.size.width * (65.0 / 160.0) - 12)
                            Text("100pt").offset(x: geo.size.width * (100.0 / 160.0) - 14)
                            Text("140pt+").offset(x: geo.size.width * (140.0 / 160.0) - 20)
                        }
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                    }
                    .frame(height: 13)
                }
            }
            .padding(14)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))

            Divider()

            // Scrollable Preset & Module Controls
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // 2. 4 One-Click Presets
                    VStack(alignment: .leading, spacing: 8) {
                        Text("一键预设风格")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.secondary)

                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                            presetCard(.minimal, widthText: "~24pt", desc: "仅空间实心饼图", disabled: false)
                            presetCard(.balanced, widthText: "~58pt", desc: "出厂默认 · 饼图 + 温度", disabled: false)
                            presetCard(.power, widthText: "~110pt", desc: "饼图 + 温度 + R/W 读写", disabled: false)
                            presetCard(
                                .dual,
                                widthText: "~136pt",
                                desc: canDualSpace
                                    ? "双盘胶囊 + 双盘温度 + R/W"
                                    : (engine.settings.preset == .dual ? "已启用（等待第 2 盘接入）" : "需先在「磁盘」勾选 ≥2 块硬盘"),
                                disabled: !canDualSpace
                            )
                        }
                    }

                    // 3. Custom Module Fine-Tuning
                    VStack(alignment: .leading, spacing: 8) {
                        Text("自定义模块微调（可多选）")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.secondary)

                        // Space Module
                        VStack(alignment: .leading, spacing: 8) {
                            Toggle("空间指示器（对齐 Finder 口径）", isOn: customBinding(\.showSpacePie))
                                .font(.system(size: 12, weight: .medium))

                            if engine.settings.showSpacePie {
                                HStack(spacing: 10) {
                                    // Safe binding: if saved style is .dualBar while 2nd disk is offline, show fallback cleanly
                                    Picker("样式", selection: Binding(
                                        get: { (engine.settings.spaceStyle == .dualBar && !canDualSpace) ? .filled : engine.settings.spaceStyle },
                                        set: { newVal in
                                            var updated = engine.settings
                                            updated.spaceStyle = newVal
                                            updated.preset = .custom
                                            engine.settings = updated
                                        }
                                    )) {
                                        Text("实心饼图 (16pt)").tag(TraySpaceStyle.filled)
                                        Text("极简环形 (16pt)").tag(TraySpaceStyle.donut)
                                        if canDualSpace {
                                            Text("双盘堆叠胶囊 (20pt)").tag(TraySpaceStyle.dualBar)
                                        }
                                    }
                                    .labelsHidden()

                                    if engine.settings.spaceStyle != .dualBar || !canDualSpace {
                                        Picker("文本", selection: customBinding(\.spaceTextMode)) {
                                            Text("仅图标（推荐）").tag(TraySpaceTextMode.none)
                                            Text("附剩余空间").tag(TraySpaceTextMode.free)
                                            Text("附已用比例").tag(TraySpaceTextMode.percent)
                                        }
                                        .labelsHidden()
                                    }
                                }
                                .padding(.leading, 20)
                            }
                        }
                        .padding(10)
                        .background(Color(nsColor: .controlBackgroundColor))
                        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.primary.opacity(0.08), lineWidth: 1))
                        .clipShape(RoundedRectangle(cornerRadius: 9))

                        // Temperature Module
                        VStack(alignment: .leading, spacing: 8) {
                            Toggle("磁盘温度", isOn: customBinding(\.showTemperature))
                                .font(.system(size: 12, weight: .medium))

                            if engine.settings.showTemperature {
                                HStack(spacing: 10) {
                                    Picker("温度源", selection: Binding(
                                        get: { (engine.settings.tempMode == .dual && !canDualTemp) ? .hottest : engine.settings.tempMode },
                                        set: { newVal in
                                            var updated = engine.settings
                                            updated.tempMode = newVal
                                            updated.preset = .custom
                                            engine.settings = updated
                                        }
                                    )) {
                                        Text("智能最热盘（异源显标）").tag(TrayTempMode.hottest)
                                        Text("锁定内置主盘").tag(TrayTempMode.primaryOnly)
                                        if canDualTemp {
                                            Text("双盘纵深堆叠").tag(TrayTempMode.dual)
                                        }
                                    }
                                    .labelsHidden()
                                    Spacer()
                                    Text("高温自动着色")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.leading, 20)
                            }
                        }
                        .padding(10)
                        .background(Color(nsColor: .controlBackgroundColor))
                        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.primary.opacity(0.08), lineWidth: 1))
                        .clipShape(RoundedRectangle(cornerRadius: 9))

                        // Read/Write Speed Module
                        HStack {
                            Toggle("实时读写速度（R / W · 44pt）", isOn: customBinding(\.showReadWrite))
                                .font(.system(size: 12, weight: .medium))
                            Spacer()
                            Text("<100KB/s 静默降暗")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        .padding(10)
                        .background(Color(nsColor: .controlBackgroundColor))
                        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.primary.opacity(0.08), lineWidth: 1))
                        .clipShape(RoundedRectangle(cornerRadius: 9))
                    }
                }
                .padding(16)
            }
        }
    }

    private func presetCard(_ preset: TrayPreset, widthText: String, desc: String, disabled: Bool) -> some View {
        let isActive = engine.settings.preset == preset && (!disabled || preset == .dual)
        return Button {
            guard !disabled else { return }
            engine.applyPreset(preset)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(preset == .balanced ? "\(preset.title) ★" : preset.title)
                        .font(.system(size: 12, weight: .semibold))
                    Spacer()
                    Text(widthText)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Text(desc)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isActive ? Color.accentColor.opacity(0.12) : Color(nsColor: .controlBackgroundColor))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(isActive ? Color.accentColor : Color.primary.opacity(0.09), lineWidth: isActive ? 1.5 : 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .opacity(disabled ? 0.48 : 1.0)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    private func customBinding<T>(_ keyPath: WritableKeyPath<AppSettings, T>) -> Binding<T> {
        Binding(
            get: { engine.settings[keyPath: keyPath] },
            set: { newValue in
                var updated = engine.settings
                updated[keyPath: keyPath] = newValue
                updated.preset = .custom
                engine.settings = updated
            }
        )
    }
}

/// Renders the exact CoreGraphics `TrayRenderer` output inside Settings with accurate Light/Dark tinting.
private struct TrayPreviewImageView: NSViewRepresentable {
    let renderer: TrayRenderer
    let monitoredDisks: [PhysicalDisk]
    let settings: AppSettings
    let hasCriticalAlert: Bool
    let isDark: Bool

    func makeNSView(context: Context) -> NSImageView {
        let iv = NSImageView()
        iv.imageScaling = .scaleNone
        iv.imageAlignment = .alignCenter
        return iv
    }

    func updateNSView(_ nsView: NSImageView, context: Context) {
        nsView.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        nsView.contentTintColor = isDark ? .white : .black
        let out = renderer.render(
            monitoredDisks: monitoredDisks,
            settings: settings,
            hasCriticalAlert: hasCriticalAlert
        )
        nsView.image = out.image
    }
}
