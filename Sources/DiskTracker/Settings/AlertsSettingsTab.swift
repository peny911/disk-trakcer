import SwiftUI
import DiskTrackerCore

/// Tab 3: Anti-spam alert thresholds (separate internal vs external NVMe temperature lines,
/// low available space warning, and immediate 0E / Critical Warning notification).
public struct AlertsSettingsTab: View {
    @Bindable public var engine: DiskMonitorEngine

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // Temperature Thresholds
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("启用磁盘高温提醒", isOn: Binding(
                        get: { engine.settings.alertTempEnabled },
                        set: { engine.settings.alertTempEnabled = $0 }
                    ))
                    .font(.system(size: 12.5, weight: .semibold))

                    Text("内置 5°C 迟滞回差 + 持续 30 秒超温门槛 + 同盘 30 分钟冷却，避免临界点反复弹窗打扰。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)

                    Divider()

                    HStack {
                        Text("内置 SSD 预警 / 告警线")
                            .font(.system(size: 12))
                        Spacer()
                        Stepper(
                            ByteFormatter.formatTemperature(engine.settings.internalWarnTempC, useFahrenheit: engine.settings.useFahrenheit),
                            value: Binding(
                                get: { engine.settings.internalWarnTempC },
                                set: { engine.settings.internalWarnTempC = min($0, engine.settings.internalAlertTempC - 5) }
                            ),
                            in: 40...80
                        )
                        .font(.system(size: 11.5, design: .monospaced))
                        Text("/")
                            .foregroundStyle(.secondary)
                        Stepper(
                            ByteFormatter.formatTemperature(engine.settings.internalAlertTempC, useFahrenheit: engine.settings.useFahrenheit),
                            value: Binding(
                                get: { engine.settings.internalAlertTempC },
                                set: { engine.settings.internalAlertTempC = max($0, engine.settings.internalWarnTempC + 5) }
                            ),
                            in: 50...90
                        )
                        .font(.system(size: 11.5, design: .monospaced))
                    }
                    .disabled(!engine.settings.alertTempEnabled)
                    .opacity(engine.settings.alertTempEnabled ? 1.0 : 0.45)

                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("外置雷电 NVMe 预警 / 告警线")
                                .font(.system(size: 12))
                            Text("外置高速 SSD 工作温度通常略高，建议设 60°C / 70°C")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Stepper(
                            ByteFormatter.formatTemperature(engine.settings.externalWarnTempC, useFahrenheit: engine.settings.useFahrenheit),
                            value: Binding(
                                get: { engine.settings.externalWarnTempC },
                                set: { engine.settings.externalWarnTempC = min($0, engine.settings.externalAlertTempC - 5) }
                            ),
                            in: 45...85
                        )
                        .font(.system(size: 11.5, design: .monospaced))
                        Text("/")
                            .foregroundStyle(.secondary)
                        Stepper(
                            ByteFormatter.formatTemperature(engine.settings.externalAlertTempC, useFahrenheit: engine.settings.useFahrenheit),
                            value: Binding(
                                get: { engine.settings.externalAlertTempC },
                                set: { engine.settings.externalAlertTempC = max($0, engine.settings.externalWarnTempC + 5) }
                            ),
                            in: 55...95
                        )
                        .font(.system(size: 11.5, design: .monospaced))
                    }
                    .disabled(!engine.settings.alertTempEnabled)
                    .opacity(engine.settings.alertTempEnabled ? 1.0 : 0.45)
                }
                .padding(12)
                .background(Color(nsColor: .controlBackgroundColor))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.08), lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: 10))

                // 0E Critical SMART Alert
                Toggle(isOn: Binding(
                    get: { engine.settings.alertCriticalSmartEnabled },
                    set: { engine.settings.alertCriticalSmartEnabled = $0 }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("0E 介质错误 / Critical Warning 强制立即通知")
                            .font(.system(size: 12.5, weight: .semibold))
                        Text("检测到任意非零介质错误或备用块低于警戒线时，立即推送系统通知并在菜单栏亮起红色警告三角。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(12)
                .background(Color(nsColor: .controlBackgroundColor))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.08), lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: 10))

                // Low Space Alert
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("启用低可用空间提醒（Finder 口径）", isOn: Binding(
                        get: { engine.settings.alertLowSpaceEnabled },
                        set: { engine.settings.alertLowSpaceEnabled = $0 }
                    ))
                    .font(.system(size: 12.5, weight: .semibold))

                    if engine.settings.alertLowSpaceEnabled {
                        HStack {
                            Text("当剩余可用空间低于")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Stepper(
                                "\(engine.settings.lowSpacePercentThreshold)%",
                                value: Binding(
                                    get: { engine.settings.lowSpacePercentThreshold },
                                    set: { engine.settings.lowSpacePercentThreshold = $0 }
                                ),
                                in: 5...30,
                                step: 5
                            )
                            .font(.system(size: 12, design: .monospaced))
                        }
                    }
                }
                .padding(12)
                .background(Color(nsColor: .controlBackgroundColor))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.08), lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }
            .padding(16)
        }
    }
}
