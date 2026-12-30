import SwiftUI
import DiskTrackerCore

/// Tab 4: General settings — customizable 4-tier refresh intervals (including SMART lifetime interval),
/// Launch at Login (SMAppService), units & Finder capacity alignment, and zero-telemetry privacy info.
public struct GeneralSettingsTab: View {
    @Bindable public var engine: DiskMonitorEngine

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // 1. 4-Tier Customizable Refresh Intervals
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("分级刷新频率")
                            .font(.system(size: 12.5, weight: .semibold))
                        Spacer()
                        Text("系统休眠自动挂起")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }

                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("实时读写速度（R / W）")
                                .font(.system(size: 12))
                            Text("仅在开启读写模块或展开面板时运行")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Picker("", selection: Binding(
                            get: { engine.settings.refreshIntervals.ioSeconds },
                            set: { engine.settings.refreshIntervals.ioSeconds = $0 }
                        )) {
                            Text("1 秒（默认）").tag(1)
                            Text("2 秒").tag(2)
                            Text("5 秒").tag(5)
                        }
                        .labelsHidden()
                        .frame(width: 130)
                    }

                    HStack {
                        Text("磁盘温度")
                            .font(.system(size: 12))
                        Spacer()
                        Picker("", selection: Binding(
                            get: { engine.settings.refreshIntervals.tempSeconds },
                            set: { engine.settings.refreshIntervals.tempSeconds = $0 }
                        )) {
                            Text("5 秒（默认）").tag(5)
                            Text("10 秒").tag(10)
                            Text("30 秒").tag(30)
                            Text("60 秒").tag(60)
                        }
                        .labelsHidden()
                        .frame(width: 130)
                    }

                    HStack {
                        Text("磁盘空间（饼图 / 剩余）")
                            .font(.system(size: 12))
                        Spacer()
                        Picker("", selection: Binding(
                            get: { engine.settings.refreshIntervals.spaceSeconds },
                            set: { engine.settings.refreshIntervals.spaceSeconds = $0 }
                        )) {
                            Text("15 秒（默认）").tag(15)
                            Text("30 秒").tag(30)
                            Text("60 秒").tag(60)
                        }
                        .labelsHidden()
                        .frame(width: 130)
                    }

                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("SMART 寿命指标")
                                .font(.system(size: 12))
                            Text("通电时长 / 剩余寿命 / TBW / 0E 错误")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Picker("", selection: Binding(
                            get: { engine.settings.refreshIntervals.smartOption },
                            set: { engine.settings.refreshIntervals.smartOption = $0 }
                        )) {
                            ForEach(SmartRefreshOption.allCases) { opt in
                                Text(opt.displayLabel).tag(opt)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 130)
                    }
                }
                .padding(12)
                .background(Color(nsColor: .controlBackgroundColor))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.08), lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: 10))

                // 2. Startup & Units
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("登录 macOS 时自动启动", isOn: Binding(
                        get: { engine.settings.launchAtLogin },
                        set: { engine.settings.launchAtLogin = $0 }
                    ))
                    .font(.system(size: 12))

                    Divider()

                    HStack {
                        Text("温度单位")
                            .font(.system(size: 12))
                        Spacer()
                        Picker("", selection: Binding(
                            get: { engine.settings.useFahrenheit },
                            set: { engine.settings.useFahrenheit = $0 }
                        )) {
                            Text("摄氏度 (°C)").tag(false)
                            Text("华氏度 (°F)").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 170)
                        .controlSize(.small)
                    }

                    HStack {
                        Text("容量进制")
                            .font(.system(size: 12))
                        Spacer()
                        Picker("", selection: Binding(
                            get: { engine.settings.useBinaryUnits },
                            set: { engine.settings.useBinaryUnits = $0 }
                        )) {
                            Text("十进制 1000").tag(false)
                            Text("二进制 1024").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 170)
                        .controlSize(.small)
                    }

                    HStack {
                        Text("APFS 可用空间口径")
                            .font(.system(size: 12))
                        Spacer()
                        Picker("", selection: Binding(
                            get: { engine.settings.alignSpaceWithFinder },
                            set: { engine.settings.alignSpaceWithFinder = $0 }
                        )) {
                            Text("与访达一致").tag(true)
                            Text("严格物理剩余").tag(false)
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 170)
                        .controlSize(.small)
                    }
                }
                .padding(12)
                .background(Color(nsColor: .controlBackgroundColor))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.08), lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: 10))

                // 3. Privacy & Open Source Notice
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("DiskTracker v1.0.0 · MIT 开源协议")
                            .font(.system(size: 12, weight: .semibold))
                        Spacer()
                        Text("100% 原生 IOKit · 零遥测")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    Text("所有磁盘健康、温度历史（<50 KB）与读写采样均完全在本地计算存储，不联网、不收集任何隐私数据。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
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
