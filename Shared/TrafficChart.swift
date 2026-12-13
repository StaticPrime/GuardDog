import Accessibility
import Charts
import GuardDogKit
import SwiftUI

/// Traffic over time as bars: sent above the line in orange, received below it in blue; or, for denied connections,
/// how many were denied, in red. Hovering shows a bar's figures; dragging across the bars chooses a range, when
/// `range` is given; with `focus`, a frame around the pointer that clicking opens. With `showsRates`, the bars are data
/// per second rather than data; `marker` draws a line at a time (where From Now starts), the time before it dimmed.
/// With `labelEvery`, a line and its time on every whole multiple of that many seconds, each time shown only while it
/// fits inside the chart. On a backdrop (`isOnBackdrop`), it's drawn in the backdrop's colours (`ChartLook.backdrop`).
struct TrafficChart: View {
    let buckets: [ChartBucket]
    let interval: DateInterval
    let step: TimeInterval
    var showsDenied = false
    var range: Binding<DateInterval?>?
    var compact = false
    var focus: ChartFocus?
    var showsRates = false
    var marker: Date?
    /// Lines and times on every whole multiple of this many seconds (60: every minute), in place of the ones the chart
    /// would choose. Its own choice changes as the time shown slides by (a time on each minute, then, as the start falls
    /// on a minute, a single one), and a time near the right edge hangs past the chart into the margin beside it; these
    /// keep their places, and a time shows once all of it fits.
    var labelEvery: TimeInterval?

    @State private var hovered: ChartBucket?
    @State private var dragging: (start: Date, end: Date)?
    /// Where the pointer is, for the focus frame.
    @State private var pointer: Date?
    /// How wide the chart is, for the time labels that have to fit in it.
    @State private var width: CGFloat = 0
    @Environment(\.isOnBackdrop) private var isOnBackdrop

    private var look: ChartLook { isOnBackdrop ? .backdrop : .panel }

    var body: some View {
        Chart {
            ForEach(buckets, id: \.start) { bucket in
                let end = bucket.start.addingTimeInterval(step)
                // Empty steps draw nothing (a bar of nothing still shows as a sliver).
                if showsDenied {
                    if bucket.counts.denied > 0 {
                        RectangleMark(xStart: .value("Start", bucket.start), xEnd: .value("End", end), yStart: .value("Denied", 0), yEnd: .value("Denied", bucket.counts.denied))
                            .foregroundStyle(look.denied)
                    }
                } else {
                    if bucket.counts.sent > 0 {
                        RectangleMark(xStart: .value("Start", bucket.start), xEnd: .value("End", end), yStart: .value("Bytes", 0.0),
                                yEnd: .value("Bytes", amount(bucket.counts.sent)))
                            .foregroundStyle(look.sent)
                    }
                    if bucket.counts.received > 0 {
                        RectangleMark(xStart: .value("Start", bucket.start), xEnd: .value("End", end), yStart: .value("Bytes", 0.0),
                                yEnd: .value("Bytes", -amount(bucket.counts.received)))
                            .foregroundStyle(look.received)
                    }
                }
            }
            if let marker, marker > interval.start, marker < interval.end {
                RectangleMark(xStart: .value("From", interval.start), xEnd: .value("To", marker))
                    .foregroundStyle(look.dimmed)
                RuleMark(x: .value("From Now", marker))
                    .foregroundStyle(look.marker)
                    .lineStyle(StrokeStyle(lineWidth: 1.5))
            }
            if let shown = shownRange {
                RectangleMark(xStart: .value("From", shown.start), xEnd: .value("To", shown.end))
                    .foregroundStyle(look.chosen)
            }
            if let hovered, focus == nil {
                RuleMark(x: .value("Time", hovered.start.addingTimeInterval(step / 2)))
                    .foregroundStyle(look.pointer)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
        }
        .chartXScale(domain: interval.start...interval.end)
        .chartYScale(domain: yDomain)
        .chartXAxis {
            if let labelEvery {
                AxisMarks(values: times(every: labelEvery)) { value in
                    AxisGridLine().foregroundStyle(look.grid)
                    if let time = value.as(Date.self), labelFits(time) {
                        AxisValueLabel(format: xFormat).font(.gd(10)).foregroundStyle(look.label)
                    }
                }
            } else {
                AxisMarks(values: .automatic(desiredCount: compact ? 3 : 6)) { _ in
                    AxisGridLine().foregroundStyle(look.grid)
                    AxisValueLabel(format: xFormat).font(.gd(10)).foregroundStyle(look.label)
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: compact ? 2 : 4)) { value in
                AxisGridLine().foregroundStyle(look.grid.opacity(0.7))
                if !compact {
                    AxisValueLabel {
                        if let number = value.as(Double.self) {
                            Text(showsDenied ? "\(Int(number))" : ChartText.bytes(UInt64(abs(number))) + (showsRates && number != 0 ? "/s" : ""))
                                .font(.gd(10))
                        }
                    }
                    .foregroundStyle(look.label)
                }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geometry in
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case let .active(point):
                            hovered = bucket(at: point, proxy, geometry)
                            if focus != nil { pointer = date(at: point, proxy, geometry) }
                        case .ended:
                            hovered = nil
                            pointer = nil
                        }
                    }
                    .gesture(range == nil ? nil : DragGesture(minimumDistance: 4)
                        .onChanged { drag in
                            guard let start = date(at: drag.startLocation, proxy, geometry), let end = date(at: drag.location, proxy, geometry) else { return }
                            dragging = (min(start, end), max(start, end))
                        }
                        .onEnded { _ in
                            if let dragging, dragging.end.timeIntervalSince(dragging.start) >= step {
                                range?.wrappedValue = snapped(DateInterval(start: dragging.start, end: dragging.end))
                            }
                            dragging = nil
                        })
                    .simultaneousGesture(range == nil ? nil : TapGesture().onEnded { range?.wrappedValue = nil })
                    .simultaneousGesture(focus == nil ? nil : SpatialTapGesture().onEnded { tap in
                        guard let focus, let date = date(at: tap.location, proxy, geometry) else { return }
                        focus.open(focus.frame(around: date, step: step, within: interval))
                    })
                if let focus, let pointer {
                    // Looked at again ten times a second: the frame widens and narrows as ⌘ and ⌥ are pressed.
                    TimelineView(.periodic(from: .now, by: 0.1)) { _ in
                        focusFrame(focus.frame(around: pointer, step: step, within: interval), proxy, geometry)
                    }
                    .allowsHitTesting(false)
                }
            }
        }
        .overlay(alignment: .topTrailing) {
            if let hovered, !compact { HoverFigures(bucket: hovered, step: step, showsDenied: showsDenied, showsRates: showsRates) }
        }
        // One element, not one for each bar; VoiceOver reads its series from the chart descriptor, step by step or as
        // an audio graph.
        .accessibilityElement(children: .ignore)
        // An image, so VoiceOver reads the summary and offers the chart's audio graph.
        .accessibilityAddTraits(.isImage)
        .accessibilityLabel(accessibilitySummary)
        .accessibilityChartDescriptor(TrafficChartDescriptor(buckets: buckets, interval: interval, step: step, showsDenied: showsDenied,
                                                             showsRates: showsRates, summary: accessibilitySummary))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    private var shownRange: DateInterval? {
        if let dragging { return DateInterval(start: dragging.start, end: dragging.end) }
        return range?.wrappedValue
    }

    /// Room above and below for the busiest bar, the same both ways so the line stays in the middle.
    private var yDomain: ClosedRange<Double> {
        if showsDenied { return 0...max(1, Double(buckets.map(\.counts.denied).max() ?? 0)) }
        let most = max(showsRates ? 64 : 1_024, buckets.map { amount(max($0.counts.sent, $0.counts.received)) }.max() ?? 0)
        return -most...most
    }

    /// A bar's height: its bytes, or its bytes a second.
    private func amount(_ bytes: UInt64) -> Double {
        showsRates && step > 0 ? Double(bytes) / step : Double(bytes)
    }

    /// Every whole multiple of `step` seconds in the time shown.
    private func times(every step: TimeInterval) -> [Date] {
        guard step > 0 else { return [] }
        let first = (interval.start.timeIntervalSince1970 / step).rounded(.up) * step
        return stride(from: first, through: interval.end.timeIntervalSince1970, by: step).map { Date(timeIntervalSince1970: $0) }
    }

    /// Whether a time's label, which starts just right of its line, ends inside the chart (whose bars span its width,
    /// with no labels beside them).
    private func labelFits(_ time: Date) -> Bool {
        guard width > 0, interval.duration > 0 else { return false }
        let x = time.timeIntervalSince(interval.start) / interval.duration * width
        let label = (time.formatted(xFormat) as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 10)]).width
        // The gap between the line and its label, and a little room to spare.
        return x + label + 8 <= width
    }

    private var xFormat: Date.FormatStyle {
        let length = interval.duration
        if length <= 3_600 { return .dateTime.hour().minute() }
        if length <= 86_400 { return .dateTime.hour() }
        if length <= 31 * 86_400 { return .dateTime.day().month(.abbreviated) }
        return .dateTime.month(.abbreviated)
    }

    private func date(at point: CGPoint, _ proxy: ChartProxy, _ geometry: GeometryProxy) -> Date? {
        guard let frame = proxy.plotFrame else { return nil }
        let x = min(max(point.x - geometry[frame].origin.x, 0), proxy.plotSize.width)
        return proxy.value(atX: x, as: Date.self)
    }

    private func bucket(at point: CGPoint, _ proxy: ChartProxy, _ geometry: GeometryProxy) -> ChartBucket? {
        guard let date = date(at: point, proxy, geometry) else { return nil }
        return buckets.last { $0.start <= date }
    }

    /// A range on whole steps.
    private func snapped(_ range: DateInterval) -> DateInterval {
        let start = (range.start.timeIntervalSince1970 / step).rounded(.down) * step
        let end = (range.end.timeIntervalSince1970 / step).rounded(.up) * step
        return DateInterval(start: Date(timeIntervalSince1970: start), end: Date(timeIntervalSince1970: max(end, start + step)))
    }

    /// The focus frame: an orange outline over the bars it covers, the chart's full height.
    @ViewBuilder
    private func focusFrame(_ frame: DateInterval, _ proxy: ChartProxy, _ geometry: GeometryProxy) -> some View {
        if let plot = proxy.plotFrame, let start = proxy.position(forX: frame.start), let end = proxy.position(forX: frame.end) {
            let area = geometry[plot]
            let shape = RoundedRectangle(cornerRadius: 3, style: .continuous)
            shape.fill(look.marker.opacity(0.12))
                .overlay(shape.strokeBorder(look.marker, lineWidth: 1.5))
                .frame(width: max(3, end - start), height: area.height)
                .position(x: area.minX + (start + end) / 2, y: area.midY)
        }
    }

    private var accessibilitySummary: String {
        let sent = buckets.reduce(0) { $0 + $1.counts.sent }, received = buckets.reduce(0) { $0 + $1.counts.received }
        if showsDenied { return "Traffic chart: \(buckets.reduce(0) { $0 + $1.counts.denied }) connections denied" }
        if showsRates {
            let most = (sent: buckets.map(\.counts.sent).max() ?? 0, received: buckets.map(\.counts.received).max() ?? 0)
            return "Traffic chart, per second: up to \(ChartText.bytes(UInt64(amount(most.sent))))/s sent, "
                + "\(ChartText.bytes(UInt64(amount(most.received))))/s received"
        }
        return "Traffic chart: \(ChartText.bytes(sent)) sent, \(ChartText.bytes(received)) received"
    }
}

extension TrafficChart {
    /// Sent and received on a backdrop, as the chart's bars and the arrows of the figures over it show them.
    static let backdropSent = ChartLook.backdrop.sent
    static let backdropReceived = ChartLook.backdrop.received
}

/// The chart's colours. On a panel (and in the menu bar panel's darker well), `Theme`'s: its grey times read at 4.5:1
/// or better on the panel in light and dark, and at 4.8:1 in the menu bar panel's well. On a backdrop, on a card there,
/// measured on the Monitor's backdrop at its lightest under a card (white at 0.08): the times, in the softer white,
/// read at 4.9:1 or better; the bars' orange (`FFB066`) at 4.0:1, their blue (`9CC9FF`) at 4.2:1 and the denied coral
/// at 3:1 or better, so each stands out from the card as a picture should.
struct ChartLook {
    let sent: Color
    let received: Color
    let denied: Color
    let grid: Color
    let label: Color
    /// The line where From Now starts, and the frame around the pointer.
    let marker: Color
    /// The time before From Now.
    let dimmed: Color
    /// The range dragged across the chart.
    let chosen: Color
    /// The line under the pointer.
    let pointer: Color

    static let panel = ChartLook(sent: Theme.sent, received: Theme.received, denied: Theme.denied, grid: Theme.divider, label: Theme.textTertiary,
                                 marker: Theme.accent, dimmed: Theme.textTertiary.opacity(0.1), chosen: Theme.accent.opacity(0.16),
                                 pointer: Theme.textTertiary.opacity(0.6))

    static let backdrop = ChartLook(sent: Theme.hex(0xFFB066), received: Theme.hex(0x9CC9FF), denied: Theme.onBackdropAlarm,
                                    grid: .white.opacity(0.12), label: Theme.onBackdropSecondary, marker: Theme.hex(0xFFB066),
                                    dimmed: .black.opacity(0.18), chosen: .white.opacity(0.14), pointer: .white.opacity(0.55))
}

/// The frame a chart draws around the pointer (GuardDog Helper's panel), and what clicking it does: how long it is
/// depends on the modifier keys held as the pointer moves or clicks (see `FocusFrame`).
struct ChartFocus {
    /// How much time the frame covers now.
    let duration: () -> TimeInterval
    /// Opens the time framed.
    let open: (DateInterval) -> Void

    func frame(around date: Date, step: TimeInterval, within interval: DateInterval) -> DateInterval {
        FocusFrame.interval(around: date, duration: duration(), step: step, within: interval)
    }
}

/// The chart for VoiceOver: data sent and received (or connections denied) as series over the time shown.
private nonisolated struct TrafficChartDescriptor: AXChartDescriptorRepresentable {
    let buckets: [ChartBucket]
    let interval: DateInterval
    let step: TimeInterval
    let showsDenied: Bool
    var showsRates = false
    let summary: String

    func makeChartDescriptor() -> AXChartDescriptor {
        let step = step
        let xAxis = AXNumericDataAxisDescriptor(title: "Time", range: interval.start.timeIntervalSince1970...interval.end.timeIntervalSince1970,
                                                gridlinePositions: []) { seconds in
            let date = Date(timeIntervalSince1970: seconds)
            return step < 86_400 ? date.formatted(date: .omitted, time: step < 60 ? .standard : .shortened) : date.formatted(date: .abbreviated, time: .omitted)
        }
        let divisor = showsRates && step > 0 ? step : 1
        let points = { (value: (HistoryCounts) -> UInt64) in
            buckets.map { AXDataPoint(x: $0.start.addingTimeInterval(step / 2).timeIntervalSince1970, y: Double(value($0.counts)) / divisor) }
        }
        if showsDenied {
            let most = Double(buckets.map(\.counts.denied).max() ?? 0)
            let yAxis = AXNumericDataAxisDescriptor(title: "Connections denied", range: 0...max(1, most), gridlinePositions: []) { "\(Int($0)) denied" }
            return AXChartDescriptor(title: "Denied connections", summary: summary, xAxis: xAxis, yAxis: yAxis,
                                     series: [AXDataSeriesDescriptor(name: "Denied", isContinuous: false, dataPoints: points { UInt64($0.denied) })])
        }
        let most = Double(buckets.map { max($0.counts.sent, $0.counts.received) }.max() ?? 0) / divisor
        let showsRates = showsRates
        let yAxis = AXNumericDataAxisDescriptor(title: showsRates ? "Data per second" : "Data", range: 0...max(1, most), gridlinePositions: []) { bytes in
            ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file) + (showsRates ? "/s" : "")
        }
        return AXChartDescriptor(title: "Traffic", summary: summary, xAxis: xAxis, yAxis: yAxis, series: [
            AXDataSeriesDescriptor(name: "Sent", isContinuous: false, dataPoints: points(\.sent)),
            AXDataSeriesDescriptor(name: "Received", isContinuous: false, dataPoints: points(\.received)),
        ])
    }

    /// The chart changes as traffic comes in: the descriptor VoiceOver holds takes the new figures.
    func updateChartDescriptor(_ descriptor: AXChartDescriptor) {
        let fresh = makeChartDescriptor()
        descriptor.title = fresh.title
        descriptor.summary = fresh.summary
        descriptor.xAxis = fresh.xAxis
        descriptor.yAxis = fresh.yAxis
        descriptor.series = fresh.series
    }
}

/// The figures of the bar under the pointer.
private struct HoverFigures: View {
    let bucket: ChartBucket
    let step: TimeInterval
    let showsDenied: Bool
    var showsRates = false

    var body: some View {
        VStack(alignment: .trailing, spacing: 1) {
            Text(time).font(.gd(10.5, .medium)).foregroundStyle(Theme.textSecondary)
            if showsDenied {
                Text("\(bucket.counts.denied) denied").font(.gd(11, .semibold)).foregroundStyle(Theme.denied)
            } else {
                Text("↑ " + figure(bucket.counts.sent)).font(.gd(11, .semibold)).foregroundStyle(Theme.accentText)
                Text("↓ " + figure(bucket.counts.received)).font(.gd(11, .semibold)).foregroundStyle(Theme.shieldText)
            }
            Text("\(bucket.counts.connections) connections").font(.gd(10.5)).foregroundStyle(Theme.textTertiary)
        }
        .monospacedDigit()
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .glassPane(in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .padding(4)
        .allowsHitTesting(false)
    }

    /// Bytes, or bytes a second while ⌥ is held.
    private func figure(_ bytes: UInt64) -> String {
        guard showsRates, step > 0 else { return ChartText.bytes(bytes) }
        return ChartText.bytes(UInt64(Double(bytes) / step)) + "/s"
    }

    private var time: String {
        let end = bucket.start.addingTimeInterval(step)
        if step < 86_400 { return bucket.start.formatted(date: .omitted, time: step < 60 ? .standard : .shortened) + " – " + end.formatted(date: .omitted, time: step < 60 ? .standard : .shortened) }
        return bucket.start.formatted(date: .abbreviated, time: .omitted)
    }
}

/// Amounts of data, short enough for a chart's labels.
enum ChartText {
    static func bytes(_ bytes: UInt64) -> String {
        bytes == 0 ? "0" : ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .file)
    }
}

/// Amounts of data as people read them: "1.2 MB".
enum ByteText {
    static func string(_ bytes: UInt64) -> String {
        bytes == 0 ? "–" : ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .file)
    }
}
