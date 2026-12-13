import Accessibility
import Charts
import GuardDogKit
import SwiftUI

/// The Statistics' chart colors, on a card on the connections' deep blue backdrop. Pictures only, each 3:1 or better
/// against the lightest such a card gets (#4C658A, where the backdrop's orange light falls near its top): sent in
/// GuardDog's orange (3.3:1) and received in the shield's blue (3.3:1); allowed in a pale green (4.7:1) and denied in a
/// coral (3.1:1), which people who see red and green alike still tell apart (OKLab ΔE 9.9 for them, 20.7 for everyone
/// else); the ports, which count rather than tell apart, in a grey (3.8:1). Words beside the bars stay white.
enum StatisticsPalette {
    static let sent = Theme.hex(0xFFAE63)
    static let received = Theme.hex(0x86C8FF)
    static let allowed = Theme.hex(0xC2F2AA)
    static let denied = Theme.hex(0xFFA4A0)
    static let count = Theme.hex(0xC8CED6)
    /// The lines behind the bars, and the line at zero: faint, as they only help the eye along.
    static let grid = Color.white.opacity(0.1)
    static let zero = Color.white.opacity(0.35)
    /// Under the pointer: a bar's time, a row of the busiest.
    static let hover = Color.white.opacity(0.08)
    /// What a bar's figures float on: a deep navy, so their white words read at 16:1 or better (13:1 at 0.88).
    static let tooltip = Theme.hex(0x0B1A33, 0.96)
}

/// What a chart over time shows.
nonisolated enum StatisticsMeasure: Sendable {
    /// Data sent above the line, received below it.
    case traffic
    /// Connections allowed, with those denied on top.
    case connections
}

// MARK: - Over time

/// Bars across the range's time, one for each of its steps: traffic, sent above the line and received below it, or
/// connections, those allowed with those denied on top. Hovering over a bar shows its figures.
struct TimeBarsChart: View {
    let statistics: TrafficStatistics
    let measure: StatisticsMeasure
    var height: CGFloat = 160

    @State private var hovered: TrafficStatistics.Bar?
    @State private var width: CGFloat = 0

    private var bars: [TrafficStatistics.Bar] { statistics.bars }
    private var range: StatisticsRange { statistics.span.range }

    var body: some View {
        Chart {
            if let hovered {
                RectangleMark(xStart: .value("Start", hovered.interval.start), xEnd: .value("End", hovered.interval.end))
                    .foregroundStyle(StatisticsPalette.hover)
            }
            if measure == .traffic {
                ForEach(bars) { bar in
                    let middle = StatisticsText.middle(bar.interval)
                    if bar.counts.sent > 0 {
                        RectangleMark(x: .value("Time", middle), yStart: .value("Data", 0.0), yEnd: .value("Data", Double(bar.counts.sent)),
                                      width: .fixed(barWidth))
                            .foregroundStyle(StatisticsPalette.sent)
                            .cornerRadius(2)
                    }
                    if bar.counts.received > 0 {
                        RectangleMark(x: .value("Time", middle), yStart: .value("Data", 0.0), yEnd: .value("Data", -Double(bar.counts.received)),
                                      width: .fixed(barWidth))
                            .foregroundStyle(StatisticsPalette.received)
                            .cornerRadius(2)
                    }
                }
                RuleMark(y: .value("Data", 0.0))
                    .foregroundStyle(StatisticsPalette.zero)
                    .lineStyle(StrokeStyle(lineWidth: 1))
            } else {
                ForEach(bars) { bar in
                    let middle = StatisticsText.middle(bar.interval)
                    if bar.allowed > 0 {
                        RectangleMark(x: .value("Time", middle), yStart: .value("Connections", 0.0), yEnd: .value("Connections", Double(bar.allowed)),
                                      width: .fixed(barWidth))
                            .foregroundStyle(StatisticsPalette.allowed)
                            .cornerRadius(2)
                    }
                    if bar.counts.denied > 0 {
                        // A sliver of the card between the two, so each part reads on its own.
                        let base = bar.allowed > 0 ? Double(bar.allowed) + stackGap : 0
                        RectangleMark(x: .value("Time", middle), yStart: .value("Connections", base),
                                      yEnd: .value("Connections", base + Double(bar.counts.denied)), width: .fixed(barWidth))
                            .foregroundStyle(StatisticsPalette.denied)
                            .cornerRadius(2)
                    }
                }
            }
        }
        .chartXScale(domain: statistics.span.interval.start...statistics.span.interval.end)
        .chartYScale(domain: yDomain)
        .chartXAxis {
            AxisMarks(values: StatisticsText.axisDates(bars, range: range, width: plotWidth)) { value in
                AxisValueLabel {
                    if let date = value.as(Date.self) { Text(StatisticsText.axisLabel(date, range: range)).font(.gd(10)) }
                }
                .foregroundStyle(Theme.onBackdropSecondary)
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: yTicks) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(StatisticsPalette.grid)
                AxisValueLabel {
                    if let number = value.as(Double.self) {
                        Text(measure == .traffic ? ChartText.bytes(UInt64(abs(number).rounded())) : Int(number.rounded()).formatted())
                            .font(.gd(10))
                            .frame(width: StatisticsText.valueLabelWidth, alignment: .trailing)
                    }
                }
                .foregroundStyle(Theme.onBackdropSecondary)
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geometry in
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case let .active(point): hovered = bar(at: point, proxy, geometry)
                        case .ended: hovered = nil
                        }
                    }
                if let hovered, let plot = proxy.plotFrame, let x = proxy.position(forX: StatisticsText.middle(hovered.interval)) {
                    let frame = geometry[plot]
                    tooltip(hovered)
                        .modifier(TooltipPlacement(x: frame.minX + x, top: frame.minY, width: geometry.size.width))
                }
            }
        }
        .frame(height: height)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        // One element, not one for each bar; VoiceOver reads the series from the chart's descriptor, bar by bar or as an
        // audio graph. (An image: an element without a kind keeps no value. The descriptor comes after the element's made.)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isImage)
        .accessibilityLabel(measure == .traffic ? "Traffic chart" : "Connections chart")
        .accessibilityValue(summary)
        .accessibilityChartDescriptor(TimeBarsDescriptor(bars: bars, range: range, measure: measure, summary: summary))
    }

    /// The plot's width, without the labels of the values beside it.
    private var plotWidth: CGFloat { max(120, width - StatisticsText.valueLabelWidth - 6) }

    /// Thin bars: at most 24 points wide, with at least 2 points between them.
    private var barWidth: CGFloat {
        let slot = plotWidth / CGFloat(max(1, bars.count))
        return max(1.5, min(24, slot - max(2, slot * 0.22)))
    }

    private var yDomain: ClosedRange<Double> {
        switch measure {
        case .traffic:
            // One scale both ways, each side tall enough for its busiest bar, and a fifth of the chart at least.
            let up = Double(bars.map(\.counts.sent).max() ?? 0), down = Double(bars.map(\.counts.received).max() ?? 0)
            let extent = max(up + down, 1_000)
            return -max(down, extent * 0.2) * 1.08...max(up, extent * 0.2) * 1.08
        case .connections:
            let most = Double(bars.map { $0.allowed + $0.counts.denied }.max() ?? 0)
            return 0...max(4, most * 1.08 + stackGap)
        }
    }

    /// Two points of the chart's height, in connections.
    private var stackGap: Double {
        let most = Double(bars.map { $0.allowed + $0.counts.denied }.max() ?? 0)
        return max(4, most * 1.08) * 2 / Double(max(40, height - 20))
    }

    private var yTicks: [Double] {
        StatisticsText.ticks(in: yDomain, count: height < 150 ? 3 : 5)
    }

    private func bar(at point: CGPoint, _ proxy: ChartProxy, _ geometry: GeometryProxy) -> TrafficStatistics.Bar? {
        guard let plot = proxy.plotFrame else { return nil }
        let frame = geometry[plot]
        guard point.x >= frame.minX, point.x <= frame.maxX, let date: Date = proxy.value(atX: point.x - frame.minX) else { return nil }
        return bars.first { $0.interval.contains(date) }
    }

    private func tooltip(_ bar: TrafficStatistics.Bar) -> ChartTooltip {
        let title = StatisticsText.barTitle(bar.interval, range: range, now: statistics.span.now)
        switch measure {
        case .traffic:
            return ChartTooltip(title: title, lines: [
                .init(color: StatisticsPalette.sent, label: "Sent", value: ByteText.string(bar.counts.sent)),
                .init(color: StatisticsPalette.received, label: "Received", value: ByteText.string(bar.counts.received)),
            ], footnote: StatisticsText.connections(bar.counts.connections))
        case .connections:
            return ChartTooltip(title: title, lines: [
                .init(color: StatisticsPalette.allowed, label: "Allowed", value: bar.allowed.formatted()),
                .init(color: StatisticsPalette.denied, label: "Denied", value: bar.counts.denied.formatted()),
            ])
        }
    }

    private var summary: String {
        StatisticsText.timeSummary(statistics, measure: measure)
    }
}

// MARK: - Hours of the day

/// An average day of the range, hour by hour: data sent above the line and received below it, averaged over the days
/// that had any traffic. Hovering over an hour shows its figures.
struct HoursOfDayChart: View {
    let statistics: TrafficStatistics
    var height: CGFloat = 130

    @State private var hovered: TrafficStatistics.HourOfDay?
    @State private var width: CGFloat = 0

    private var hours: [TrafficStatistics.HourOfDay] { statistics.hoursOfDay }

    var body: some View {
        Chart {
            if let hovered {
                RectangleMark(xStart: .value("Hour", Double(hovered.hour)), xEnd: .value("Hour", Double(hovered.hour + 1)))
                    .foregroundStyle(StatisticsPalette.hover)
            }
            ForEach(hours) { hour in
                if hour.sent > 0 {
                    RectangleMark(x: .value("Hour", Double(hour.hour) + 0.5), yStart: .value("Data", 0.0), yEnd: .value("Data", Double(hour.sent)),
                                  width: .fixed(barWidth))
                        .foregroundStyle(StatisticsPalette.sent)
                        .cornerRadius(2)
                }
                if hour.received > 0 {
                    RectangleMark(x: .value("Hour", Double(hour.hour) + 0.5), yStart: .value("Data", 0.0), yEnd: .value("Data", -Double(hour.received)),
                                  width: .fixed(barWidth))
                        .foregroundStyle(StatisticsPalette.received)
                        .cornerRadius(2)
                }
            }
            RuleMark(y: .value("Data", 0.0))
                .foregroundStyle(StatisticsPalette.zero)
                .lineStyle(StrokeStyle(lineWidth: 1))
        }
        .chartXScale(domain: 0.0...24.0)
        .chartYScale(domain: yDomain)
        .chartXAxis {
            AxisMarks(values: stride(from: 0.0, to: 24.0, by: plotWidth < 260 ? 6 : 3).map { $0 }) { value in
                AxisValueLabel {
                    if let hour = value.as(Double.self) { Text(StatisticsText.hourLabel(Int(hour))).font(.gd(10)) }
                }
                .foregroundStyle(Theme.onBackdropSecondary)
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: StatisticsText.ticks(in: yDomain, count: 3)) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(StatisticsPalette.grid)
                AxisValueLabel {
                    if let number = value.as(Double.self) {
                        Text(ChartText.bytes(UInt64(abs(number).rounded())))
                            .font(.gd(10))
                            .frame(width: StatisticsText.valueLabelWidth, alignment: .trailing)
                    }
                }
                .foregroundStyle(Theme.onBackdropSecondary)
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geometry in
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case let .active(point): hovered = hour(at: point, proxy, geometry)
                        case .ended: hovered = nil
                        }
                    }
                if let hovered, let plot = proxy.plotFrame, let x = proxy.position(forX: Double(hovered.hour) + 0.5) {
                    let frame = geometry[plot]
                    ChartTooltip(title: StatisticsText.hourTitle(hovered.hour), lines: [
                        .init(color: StatisticsPalette.sent, label: "Sent", value: ByteText.string(hovered.sent)),
                        .init(color: StatisticsPalette.received, label: "Received", value: ByteText.string(hovered.received)),
                    ], footnote: "On an average day")
                    .modifier(TooltipPlacement(x: frame.minX + x, top: frame.minY, width: geometry.size.width))
                }
            }
        }
        .frame(height: height)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isImage)
        .accessibilityLabel("Hours of the day chart")
        .accessibilityValue(summary)
        .accessibilityChartDescriptor(HoursDescriptor(hours: hours, summary: summary))
    }

    private var plotWidth: CGFloat { max(120, width - StatisticsText.valueLabelWidth - 6) }

    private var barWidth: CGFloat {
        let slot = plotWidth / 24
        return max(1.5, min(24, slot - max(2, slot * 0.22)))
    }

    private var yDomain: ClosedRange<Double> {
        let up = Double(hours.map(\.sent).max() ?? 0), down = Double(hours.map(\.received).max() ?? 0)
        let extent = max(up + down, 1_000)
        return -max(down, extent * 0.2) * 1.08...max(up, extent * 0.2) * 1.08
    }

    private func hour(at point: CGPoint, _ proxy: ChartProxy, _ geometry: GeometryProxy) -> TrafficStatistics.HourOfDay? {
        guard let plot = proxy.plotFrame else { return nil }
        let frame = geometry[plot]
        guard point.x >= frame.minX, point.x <= frame.maxX, let value: Double = proxy.value(atX: point.x - frame.minX) else { return nil }
        let hour = min(23, max(0, Int(value.rounded(.down))))
        return hours.first { $0.hour == hour }
    }

    private var summary: String {
        guard let busiest = statistics.busiestHour else { return "No traffic" }
        return "An average day with traffic, over \(statistics.span.range.phrase). "
            + "The busiest hour: \(StatisticsText.hourTitle(busiest.hour)), \(ByteText.string(busiest.total))."
    }
}

// MARK: - Hovering

/// A bar's figures, beside it: the time, then each part with its color and its value, in white on deep navy.
struct ChartTooltip: View {
    struct Line: Identifiable {
        var color: Color?
        var label: String
        var value: String
        var id: String { label }
    }

    let title: String
    let lines: [Line]
    var footnote: String?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.gd(11, .semibold)).foregroundStyle(Theme.onBackdrop)
            ForEach(lines) { line in
                HStack(spacing: 6) {
                    if let color = line.color {
                        RoundedRectangle(cornerRadius: 2, style: .continuous).fill(color).frame(width: 8, height: 8)
                    }
                    Text(line.label).font(.gd(11)).foregroundStyle(Theme.onBackdropSecondary)
                    Spacer(minLength: 14)
                    Text(line.value).font(.gd(11.5, .semibold)).foregroundStyle(Theme.onBackdrop).monospacedDigit()
                }
            }
            if let footnote {
                Text(footnote).font(.gd(10.5)).foregroundStyle(Theme.onBackdropSecondary).monospacedDigit()
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(minWidth: 150, alignment: .leading)
        .background {
            shape.fill(StatisticsPalette.tooltip)
            shape.strokeBorder(.white.opacity(0.18))
        }
        .shadow(color: .black.opacity(0.3), radius: 8, y: 3)
    }
}

/// Puts a tooltip beside the point `x` (to its right, or to its left past the middle of the chart), at the top of the
/// plot, inside the chart.
struct TooltipPlacement: ViewModifier {
    let x: CGFloat
    let top: CGFloat
    let width: CGFloat

    func body(content: Content) -> some View {
        content
            .fixedSize()
            .alignmentGuide(.leading) { size in
                let leftward = x > width / 2
                let start = leftward ? x - 10 - size.width : x + 10
                return -min(max(0, start), max(0, width - size.width))
            }
            .alignmentGuide(.top) { _ in -(top + 2) }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .allowsHitTesting(false)
    }
}

// MARK: - Words

/// The words and numbers around the charts.
nonisolated enum StatisticsText {
    /// How wide the labels of a chart's values are: the same in every chart, so charts over the same time line up.
    static let valueLabelWidth: CGFloat = 46

    static func middle(_ interval: DateInterval) -> Date {
        interval.start.addingTimeInterval(interval.duration / 2)
    }

    /// "1.2 MB", or "–" for none.
    static func bytes(_ bytes: UInt64) -> String {
        bytes == 0 ? "–" : ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .file)
    }

    static func connections(_ count: Int) -> String {
        count == 1 ? "1 connection" : "\(count.formatted()) connections"
    }

    /// When the range started: "Since 14:48", "Since Wed 16:00", "Since Thu, Mar 5, 18:00", "Since Feb 11", "Since
    /// April 2025".
    static func since(_ span: StatisticsSpan) -> String {
        let start = span.interval.start
        let time: String = switch span.range {
        case .hour: start.formatted(date: .omitted, time: .shortened)
        case .day: start.formatted(.dateTime.weekday(.abbreviated).hour().minute())
        case .week: start.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute())
        case .month: start.formatted(.dateTime.month(.abbreviated).day())
        case .year: start.formatted(.dateTime.month(.wide).year())
        }
        return "Since " + time
    }

    /// How long each bar is, for sentences: "a bar for each hour".
    static func barLength(_ range: StatisticsRange) -> String {
        switch range {
        case .hour: "a bar for each minute"
        case .day: "a bar for each hour"
        case .week: "a bar for each quarter of a day"
        case .month: "a bar for each day"
        case .year: "a bar for each month"
        }
    }

    /// A bar's time: "14:05 – 14:06", "Wed 14:00 – 15:00", "Mon, Mar 9, 06:00 – 12:00", "Monday, Mar 9", "March 2026";
    /// the bar going on now ends "now".
    static func barTitle(_ interval: DateInterval, range: StatisticsRange, now: Date) -> String {
        let end = interval.end > now ? "now" : interval.end.formatted(date: .omitted, time: .shortened)
        switch range {
        case .hour:
            return interval.start.formatted(date: .omitted, time: .shortened) + " – " + end
        case .day:
            return interval.start.formatted(.dateTime.weekday(.abbreviated).hour().minute()) + " – " + end
        case .week:
            return interval.start.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute()) + " – " + end
        case .month:
            return interval.start.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
        case .year:
            return interval.start.formatted(.dateTime.month(.wide).year())
        }
    }

    /// Where the time axis is labelled, as many as fit: every 10 minutes, every 3 hours, each day (at noon, the middle
    /// of its quarters), every 7th day back from today, each month.
    static func axisDates(_ bars: [TrafficStatistics.Bar], range: StatisticsRange, width: CGFloat, calendar: Calendar = .current) -> [Date] {
        let candidates: [Date]
        let spacing: CGFloat
        switch range {
        case .hour:
            candidates = bars.map(\.interval.start).filter { calendar.component(.minute, from: $0) % 10 == 0 }
            spacing = 46
        case .day:
            candidates = bars.map(\.interval.start).filter { calendar.component(.hour, from: $0) % 3 == 0 }
            spacing = 40
        case .week:
            candidates = bars.map(\.interval.start).filter { calendar.component(.hour, from: $0) == 12 }
            spacing = 58
        case .month:
            candidates = bars.enumerated().filter { (bars.count - 1 - $0.offset) % 7 == 0 }.map { middle($0.element.interval) }
            spacing = 54
        case .year:
            candidates = bars.map { middle($0.interval) }
            spacing = 34
        }
        let fits = max(2, Int(width / spacing))
        guard candidates.count > fits else { return candidates }
        // Every second (or third…) one, counted back from the newest.
        let every = Int((Double(candidates.count) / Double(fits)).rounded(.up))
        return candidates.reversed().enumerated().filter { $0.offset % every == 0 }.map(\.element).reversed()
    }

    static func axisLabel(_ date: Date, range: StatisticsRange) -> String {
        switch range {
        case .hour: date.formatted(date: .omitted, time: .shortened)
        case .day: date.formatted(.dateTime.hour())
        case .week: date.formatted(.dateTime.weekday(.abbreviated).day())
        case .month: date.formatted(.dateTime.month(.abbreviated).day())
        case .year: date.formatted(.dateTime.month(.abbreviated))
        }
    }

    /// "14" or "2 PM", as the Mac shows hours.
    static func hourLabel(_ hour: Int) -> String {
        hourDate(hour).formatted(.dateTime.hour())
    }

    /// "14:00 – 15:00".
    static func hourTitle(_ hour: Int) -> String {
        hourDate(hour).formatted(date: .omitted, time: .shortened) + " – " + hourDate((hour + 1) % 24).formatted(date: .omitted, time: .shortened)
    }

    private static func hourDate(_ hour: Int) -> Date {
        let calendar = Calendar.current
        return calendar.date(bySettingHour: hour, minute: 0, second: 0, of: calendar.startOfDay(for: Date(timeIntervalSince1970: 1_700_000_000))) ?? Date()
    }

    /// Round values for an axis: 0 and steps of 1, 2 or 5 times a power of ten, both ways from 0 when it's in the middle.
    static func ticks(in domain: ClosedRange<Double>, count: Int) -> [Double] {
        let extent = domain.upperBound - domain.lowerBound
        guard extent > 0, count > 0 else { return [0] }
        let rough = extent / Double(count)
        let power = pow(10, (log10(rough)).rounded(.down))
        let step = [1.0, 2, 5, 10].map { $0 * power }.first { $0 >= rough } ?? 10 * power
        let first = Int((domain.lowerBound / step).rounded(.up)), last = Int((domain.upperBound / step).rounded(.down))
        guard first <= last else { return [0] }
        return (first...last).map { Double($0) * step }
    }

    /// What VoiceOver says of a chart over time.
    static func timeSummary(_ statistics: TrafficStatistics, measure: StatisticsMeasure) -> String {
        let range = statistics.span.range
        let figures = statistics.figures
        switch measure {
        case .traffic:
            var summary = "\(range.phrase.capitalizedFirst), \(barLength(range)): \(bytes(figures.sent)) sent, \(bytes(figures.received)) received."
            if let busiest = statistics.busiestBar {
                summary += " The busiest: \(barTitle(busiest.interval, range: range, now: statistics.span.now)), "
                    + "\(bytes(busiest.counts.sent + busiest.counts.received))."
            }
            return summary
        case .connections:
            let allowed = max(0, figures.connections - figures.denied)
            var summary = "\(range.phrase.capitalizedFirst), \(barLength(range)): \(allowed.formatted()) allowed, \(figures.denied.formatted()) denied."
            if let most = statistics.bars.filter({ $0.counts.denied > 0 }).max(by: { $0.counts.denied < $1.counts.denied }) {
                summary += " The most denied: \(barTitle(most.interval, range: range, now: statistics.span.now)), \(most.counts.denied.formatted())."
            }
            return summary
        }
    }
}

extension String {
    /// The string with its first letter a capital: "The last 7 days".
    nonisolated var capitalizedFirst: String {
        prefix(1).uppercased() + dropFirst()
    }
}

// MARK: - VoiceOver

/// A chart over time for VoiceOver: a category for each bar, with the data sent and received, or the connections allowed
/// and denied, as series.
nonisolated struct TimeBarsDescriptor: AXChartDescriptorRepresentable {
    let bars: [TrafficStatistics.Bar]
    let range: StatisticsRange
    let measure: StatisticsMeasure
    let summary: String

    func makeChartDescriptor() -> AXChartDescriptor {
        let now = Date()
        let titles = bars.map { StatisticsText.barTitle($0.interval, range: range, now: now) }
        let xAxis = AXCategoricalDataAxisDescriptor(title: "Time", categoryOrder: titles)
        let points = { (value: (TrafficStatistics.Bar) -> Double) in
            zip(titles, bars).map { AXDataPoint(x: $0.0, y: value($0.1)) }
        }
        switch measure {
        case .traffic:
            let most = Double(bars.map { max($0.counts.sent, $0.counts.received) }.max() ?? 0)
            let yAxis = AXNumericDataAxisDescriptor(title: "Data", range: 0...max(1, most), gridlinePositions: []) { bytes in
                ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
            }
            return AXChartDescriptor(title: "Traffic", summary: summary, xAxis: xAxis, yAxis: yAxis, series: [
                AXDataSeriesDescriptor(name: "Sent", isContinuous: false, dataPoints: points { Double($0.counts.sent) }),
                AXDataSeriesDescriptor(name: "Received", isContinuous: false, dataPoints: points { Double($0.counts.received) }),
            ])
        case .connections:
            let most = Double(bars.map { max($0.allowed, $0.counts.denied) }.max() ?? 0)
            let yAxis = AXNumericDataAxisDescriptor(title: "Connections", range: 0...max(1, most), gridlinePositions: []) { "\(Int($0))" }
            return AXChartDescriptor(title: "Connections", summary: summary, xAxis: xAxis, yAxis: yAxis, series: [
                AXDataSeriesDescriptor(name: "Allowed", isContinuous: false, dataPoints: points { Double($0.allowed) }),
                AXDataSeriesDescriptor(name: "Denied", isContinuous: false, dataPoints: points { Double($0.counts.denied) }),
            ])
        }
    }

    /// The figures change as they're asked for again: the descriptor VoiceOver holds takes the new ones.
    func updateChartDescriptor(_ descriptor: AXChartDescriptor) {
        let fresh = makeChartDescriptor()
        descriptor.title = fresh.title
        descriptor.summary = fresh.summary
        descriptor.xAxis = fresh.xAxis
        descriptor.yAxis = fresh.yAxis
        descriptor.series = fresh.series
    }
}

/// An average day for VoiceOver: a category for each hour, with the data sent and received as series.
nonisolated struct HoursDescriptor: AXChartDescriptorRepresentable {
    let hours: [TrafficStatistics.HourOfDay]
    let summary: String

    func makeChartDescriptor() -> AXChartDescriptor {
        let titles = hours.map { StatisticsText.hourTitle($0.hour) }
        let xAxis = AXCategoricalDataAxisDescriptor(title: "Hour of the day", categoryOrder: titles)
        let most = Double(hours.map { max($0.sent, $0.received) }.max() ?? 0)
        let yAxis = AXNumericDataAxisDescriptor(title: "Data on an average day", range: 0...max(1, most), gridlinePositions: []) { bytes in
            ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
        }
        return AXChartDescriptor(title: "Hours of the day", summary: summary, xAxis: xAxis, yAxis: yAxis, series: [
            AXDataSeriesDescriptor(name: "Sent", isContinuous: false, dataPoints: zip(titles, hours).map { AXDataPoint(x: $0.0, y: Double($0.1.sent)) }),
            AXDataSeriesDescriptor(name: "Received", isContinuous: false,
                                   dataPoints: zip(titles, hours).map { AXDataPoint(x: $0.0, y: Double($0.1.received)) }),
        ])
    }

    func updateChartDescriptor(_ descriptor: AXChartDescriptor) {
        let fresh = makeChartDescriptor()
        descriptor.title = fresh.title
        descriptor.summary = fresh.summary
        descriptor.xAxis = fresh.xAxis
        descriptor.yAxis = fresh.yAxis
        descriptor.series = fresh.series
    }
}
