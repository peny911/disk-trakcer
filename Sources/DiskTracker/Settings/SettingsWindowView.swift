import SwiftUI
import DiskTrackerCore

public enum SettingsTab: String, CaseIterable, Identifiable {
    case menuBar = "菜单栏"
    case disks = "磁盘"
    case alerts = "告警"
    case general = "通用"

    public var id: String { rawValue }

    public var symbol: String {
        switch self {
        case .menuBar: return "menubar.rectangle"
        case .disks: return "internaldrive"
        case .alerts: return "bell.badge"
        case .general: return "gearshape"
        }
    }
}

public struct SettingsWindowView: View {
    @Bindable public var engine: DiskMonitorEngine
    @ViewState private var selectedTab: SettingsTab

    public init(engine: DiskMonitorEngine, initialTab: SettingsTab = .menuBar) {
        self.engine = engine
        self._selectedTab = ViewState(initialValue: initialTab)
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Native-feeling segmented toolbar header
            HStack(spacing: 6) {
                ForEach(SettingsTab.allCases) { tab in
                    Button {
                        selectedTab = tab
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: tab.symbol)
                                .font(.system(size: 12))
                            Text(tab.rawValue)
                                .font(.system(size: 12, weight: selectedTab == tab ? .semibold : .medium))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(selectedTab == tab ? Color.accentColor : Color.clear)
                        .foregroundStyle(selectedTab == tab ? Color.white : Color.secondary)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color.primary.opacity(0.03))

            Divider()

            Group {
                switch selectedTab {
                case .menuBar:
                    MenuBarSettingsTab(engine: engine)
                case .disks:
                    DisksSettingsTab(engine: engine)
                case .alerts:
                    AlertsSettingsTab(engine: engine)
                case .general:
                    GeneralSettingsTab(engine: engine)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 540, height: 560)
    }
}
