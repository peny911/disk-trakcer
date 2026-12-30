import SwiftUI
import Charts
import DiskTrackerCore

/// Interactive Swift Charts temperature history view (`15m | 1h | 24h`) featuring:
/// - True sleep-gap breaks using `series: .value("Segment", point.segmentID)`
/// - Exact `plotFrame` coordinate mapping for hover scrubber
/// - Dynamic Y-axis with labeled dashed alert threshold line when approaching limit
/// - Single-point `PointMark` visibility right after wake from sleep
public struct TempChartView: View {
    public let disk: PhysicalDisk
    public let samples: [TempSample]
    public let selectedRange: TempHistoryRange
    public let onRangeChanged: (TempHistoryRange) -> Void
    public let settings: AppSettings

    @ViewState private var hoveredDate: Date?

    private static let timeFormatter: DateFormatter = {
        let tf = DateFormatter()
        tf.dateFormat = "HH:mm"
        return tf
    }()

    private struct SleepGap: Identifiable {
        let id: String
        let start: Date
        let end: Date
        let showLabel: Bool
    }

    public init(
        disk: PhysicalDisk,
        samples: [TempSample],
        selectedRange: TempHistoryRange,
        onRangeChanged: @escaping (TempHistoryRange) -> Void,
        settings: AppSettings
    ) {
        self.disk = disk
        self.samples = samples
        self.selectedRange = selectedRange
        self.onRangeChanged = onRangeChanged
        self.settings = settings
    }

    private var thresholds: (warn: Int, alert: Int) {
        settings.tempThresholds(for: disk)
    }

    private var currentTemp: Int? {
        disk.smart?.temperatureCelsius ?? samples.last?.celsius
    }

    private var strokeColor: Color {
        guard let t = currentTemp else { return .accentColor }
        if t >= thresholds.alert { return .red }
        if t >= thresholds.warn { return .orange }
        return .accentColor
    }

    private var yDomain: ClosedRange<Int> {
        var values = samples.map(\.celsius)
        if let t = currentTemp { values.append(t) }
        guard let minVal = values.min(), let maxVal = values.max() else {
            return 25...60
        }
        let lower = max(0, minVal - 3)
        let shouldShowThreshold = maxVal >= (thresholds.alert - 10)
        let upper = max(maxVal + 3, shouldShowThreshold ? (thresholds.alert + 4) : (maxVal + 4))
        return lower...max(lower + 8, upper)
    }

    private var showAlertLine: Bool {
        var values = samples.map(\.celsius)
        if let t = currentTemp { values.append(t) }
        let maxVal = values.max() ?? 0
        return maxVal >= (thresholds.alert - 10)
    }

    private var sleepGaps: [SleepGap] {
        guard samples.count >= 2,
              let firstTime = samples.first?.timestamp,
              let lastTime = samples.last?.timestamp else { return [] }
        let totalSpan = max(1.0, lastTime.timeIntervalSince(firstTime))
        var gaps: [SleepGap] = []
        for i in 1..<samples.count {
            let prev = samples[i - 1]
            let curr = samples[i]
            let delta = curr.timestamp.timeIntervalSince(prev.timestamp)
            if curr.segmentID != prev.segmentID && delta > 60 {
                gaps.append(SleepGap(
                    id: "\(prev.segmentID)-\(curr.segmentID)-\(i)",
                    start: prev.timestamp,
                    end: curr.timestamp,
                    showLabel: (delta / totalSpan) >= 0.12
                ))
            }
        }
        return gaps
    }

    /// Single-point segments (e.g. first reading right after waking from sleep) need a PointMark to be visible.
    private var isolatedPoints: [TempSample] {
        let counts = Dictionary(grouping: samples, by: \.segmentID).mapValues(\.count)
        return samples.filter { (counts[$0.segmentID] ?? 0) == 1 }
    }

    private var hoveredSample: TempSample? {
        guard let hoveredDate, !samples.isEmpty else { return nil }
        if sleepGaps.contains(where: { hoveredDate > $0.start && hoveredDate < $0.end }) {
            return nil
        }
        return samples.min(by: { abs($0.timestamp.timeIntervalSince(hoveredDate)) < abs($1.timestamp.timeIntervalSince(hoveredDate)) })
    }

    private var isHoveringGap: Bool {
        guard let hoveredDate else { return false }
        return sleepGaps.contains(where: { hoveredDate > $0.start && hoveredDate < $0.end })
    }

    private var headerRightText: String {
        if isHoveringGap, let hd = hoveredDate {
            return "\(Self.timeFormatter.string(from: hd)) · 休眠未采样"
        }
        if let hs = hoveredSample {
            let t = ByteFormatter.formatTemperature(hs.celsius, useFahrenheit: settings.useFahrenheit)
            return "\(Self.timeFormatter.string(from: hs.timestamp)) · \(t)"
        }
        var allVals = samples.map(\.celsius)
        if let t = currentTemp { allVals.append(t) }
        guard let lo = allVals.min(), let hi = allVals.max() else { return "--" }
        let loStr = ByteFormatter.formatTemperature(lo, useFahrenheit: settings.useFahrenheit, includeUnit: false)
        let hiStr = ByteFormatter.formatTemperature(hi, useFahrenheit: settings.useFahrenheit, includeUnit: false)
        return "\(loStr)–\(hiStr)"
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("温度")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)

                HStack(spacing: 2) {
                    ForEach(TempHistoryRange.allCases) { r in
                        Button {
                            onRangeChanged(r)
                        } label: {
                            Text(r.rawValue)
                                .font(.system(size: 10, weight: selectedRange == r ? .semibold : .regular))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(selectedRange == r ? Color.accentColor : Color.clear)
                                .foregroundStyle(selectedRange == r ? Color.white : Color.secondary)
                                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }

                Spacer()

                Text(headerRightText)
                    .font(.system(size: 11, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            if samples.count >= 2 {
                Chart {
                    ForEach(sleepGaps) { gap in
                        RectangleMark(
                            xStart: .value("GapStart", gap.start),
                            xEnd: .value("GapEnd", gap.end),
                            yStart: .value("MinY", yDomain.lowerBound),
                            yEnd: .value("MaxY", yDomain.upperBound)
                        )
                        .foregroundStyle(Color.primary.opacity(0.05))
                        .annotation(position: .overlay, alignment: .bottom) {
                            if gap.showLabel {
                                Text("☾ 休眠")
                                    .font(.system(size: 8.5))
                                    .foregroundStyle(.secondary)
                                    .padding(.bottom, 2)
                            }
                        }
                    }

                    if showAlertLine {
                        RuleMark(y: .value("Alert", thresholds.alert))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                            .foregroundStyle(Color.red.opacity(0.55))
                            .annotation(position: .top, alignment: .trailing) {
                                Text(ByteFormatter.formatTemperature(thresholds.alert, useFahrenheit: settings.useFahrenheit, includeUnit: false))
                                    .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                                    .foregroundStyle(Color.red.opacity(0.8))
                            }
                    }

                    ForEach(Array(samples.enumerated()), id: \.offset) { _, point in
                        AreaMark(
                            x: .value("Time", point.timestamp),
                            yStart: .value("Base", yDomain.lowerBound),
                            yEnd: .value("Temp", point.celsius),
                            series: .value("Segment", point.segmentID)
                        )
                        .interpolationMethod(.monotone)
                        .foregroundStyle(
                            LinearGradient(
                                colors: [strokeColor.opacity(0.24), strokeColor.opacity(0.01)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )

                        LineMark(
                            x: .value("Time", point.timestamp),
                            y: .value("Temp", point.celsius),
                            series: .value("Segment", point.segmentID)
                        )
                        .interpolationMethod(.monotone)
                        .lineStyle(StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                        .foregroundStyle(strokeColor)
                    }

                    ForEach(Array(isolatedPoints.enumerated()), id: \.offset) { _, pt in
                        PointMark(
                            x: .value("IsoTime", pt.timestamp),
                            y: .value("IsoTemp", pt.celsius)
                        )
                        .symbolSize(22)
                        .foregroundStyle(strokeColor)
                    }

                    if let hoveredDate {
                        RuleMark(x: .value("Hover", hoveredDate))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 2]))
                            .foregroundStyle(Color.secondary.opacity(0.7))
                    }
                    if let hs = hoveredSample {
                        PointMark(
                            x: .value("HoverTime", hs.timestamp),
                            y: .value("HoverTemp", hs.celsius)
                        )
                        .symbolSize(36)
                        .foregroundStyle(strokeColor)
                    }
                }
                .chartXAxis(.hidden)
                .chartYAxis(.hidden)
                .chartYScale(domain: yDomain)
                .frame(height: 54)
                .chartOverlay { proxy in
                    GeometryReader { geo in
                        Rectangle()
                            .fill(.clear)
                            .contentShape(Rectangle())
                            .onContinuousHover { phase in
                                switch phase {
                                case .active(let loc):
                                    if let plotAnchor = proxy.plotFrame {
                                        let plotRect = geo[plotAnchor]
                                        let xInPlot = loc.x - plotRect.origin.x
                                        if xInPlot >= 0 && xInPlot <= plotRect.width,
                                           let date: Date = proxy.value(atX: xInPlot) {
                                            hoveredDate = date
                                        }
                                    }
                                case .ended:
                                    hoveredDate = nil
                                }
                            }
                    }
                }
            } else {
                HStack {
                    Spacer()
                    Text("正在采集温度曲线样本...")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(height: 54)
            }
        }
        .padding(8)
        .background(Color.primary.opacity(0.04))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Color.primary.opacity(0.07), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}
