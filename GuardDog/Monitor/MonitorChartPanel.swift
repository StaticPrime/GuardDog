import AppKit
import GuardDogKit
import SwiftUI

/// Above the list: the traffic chart, with its page (a minute to a year), back, forward and Now, and the range dragged
/// across it; then the filter bar. ⌘-clicking back or forward goes to the first or the last page; holding ⌥ shows the
/// data per second.
struct MonitorChartPanel: View {
    let monitor: MonitorModel
    /// The Map view's panel: a smaller chart, over the time it shows between back and forward, with zoom out and in and
    /// Now (no page picker, and no totals: the panel shows them).
    var compact = false
    private var option: OptionKey { OptionKey.shared }

    var body: some View {
        if compact {
            compactBody
        } else {
            fullBody
        }
    }

    private var fullBody: some View {
        VStack(spacing: 6) {
            // The pages side by side, with the page's time and totals while there's room, then the totals alone, then
            // neither; in a window too narrow even for that, the pages as a pop-up menu.
            ViewThatFits(in: .horizontal) {
                header(pagesSideBySide: true, showsTime: true)
                header(pagesSideBySide: true, showsTime: false)
                header(pagesSideBySide: true, showsTime: nil)
                header(pagesSideBySide: false, showsTime: false)
                header(pagesSideBySide: false, showsTime: nil)
            }
            TrafficChart(buckets: monitor.chart, interval: monitor.page.interval(endingAt: monitor.pageEnd), step: monitor.chartStep,
                         showsDenied: monitor.verdict == .denied,
                         range: Binding(get: { monitor.chosenRange }, set: { monitor.chosenRange = $0 }),
                         showsRates: option.isDown, marker: monitor.fromNow)
                .frame(height: 104)
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 6)
        .background(Theme.surface)
    }

    /// The Map view's panel: the chart, then zoom out and in, back, the time shown, forward and Now.
    private var compactBody: some View {
        VStack(spacing: 4) {
            TrafficChart(buckets: monitor.chart, interval: monitor.page.interval(endingAt: monitor.pageEnd), step: monitor.chartStep,
                         showsDenied: monitor.verdict == .denied,
                         range: Binding(get: { monitor.chosenRange }, set: { monitor.chosenRange = $0 }),
                         compact: true, showsRates: option.isDown, marker: monitor.fromNow)
                .frame(height: 64)
            HStack(spacing: 0) {
                IconButton(symbol: "minus.magnifyingglass", help: "Zoom Out: More Time (⌘−)", size: 22, iconSize: 11.5,
                           isDisabled: !monitor.canZoomOut) { monitor.zoom(in: false) }
                IconButton(symbol: "plus.magnifyingglass", help: "Zoom In: Less Time (⌘+)", size: 22, iconSize: 11.5,
                           isDisabled: !monitor.canZoomIn) { monitor.zoom(in: true) }
                Spacer(minLength: 4)
                IconButton(symbol: "chevron.left", help: "Back a Page (⌘-click: the First Page)", size: 22, iconSize: 11, isDisabled: !monitor.canGoBack) {
                    if NSEvent.modifierFlags.contains(.command) { monitor.jumpToFirstPage() } else { monitor.pageBack() }
                }
                compactTime
                    .frame(maxWidth: .infinity)
                IconButton(symbol: "chevron.right", help: "Forward a Page (⌘-click: the Last Page)", size: 22, iconSize: 11,
                           isDisabled: monitor.pageEnd == nil) {
                    if NSEvent.modifierFlags.contains(.command) { monitor.jumpToNow() } else { monitor.pageForward() }
                }
                Spacer(minLength: 4)
                BarButton(title: "Now", help: "Back to now", isDisabled: monitor.pageEnd == nil && monitor.chosenRange == nil) { monitor.jumpToNow() }
                    .fixedSize()
            }
        }
    }

    /// The time the compact chart shows, in words ("Last hour", "Today 13:00–14:00"), or the range dragged across it,
    /// with ✕ to clear it.
    @ViewBuilder private var compactTime: some View {
        if let range = monitor.chosenRange {
            HStack(spacing: 1) {
                Text(Self.describe(range)).font(.gd(11, .medium)).foregroundStyle(Theme.accentText)
                    .lineLimit(1).minimumScaleFactor(0.75).truncationMode(.middle)
                IconButton(symbol: "xmark.circle.fill", help: "Clear the Chosen Range", size: 18, iconSize: 10.5, tint: Theme.textTertiary) {
                    monitor.chosenRange = nil
                }
            }
            .help("Only \(Self.describe(range)) is shown: drag across the chart for another time")
        } else {
            Text(Self.shown(monitor.page, endingAt: monitor.pageEnd))
                .font(.gd(11, .medium)).foregroundStyle(Theme.textSecondary).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.75)
                .help("The time shown: drag across the chart for part of it; hold ⌥ for data per second")
        }
    }

    /// A page in words: "Last hour" when it ends now, else when it was.
    static func shown(_ page: ChartPage, endingAt end: Date?) -> String {
        guard end == nil else { return describe(page.interval(endingAt: end)) }
        switch page {
        case .minute: return "Last minute"
        case .twoMinutes: return "Last 2 minutes"
        case .fiveMinutes: return "Last 5 minutes"
        case .tenMinutes: return "Last 10 minutes"
        case .hour: return "Last hour"
        case .fiveHours: return "Last 5 hours"
        case .day: return "Last 24 hours"
        case .threeDays: return "Last 3 days"
        case .week: return "Last 7 days"
        case .month: return "Last 30 days"
        case .year: return "Last 52 weeks"
        }
    }

    /// What was sent and received in the time the chart shows: its page, or the range dragged across it.
    static func totals(_ monitor: MonitorModel) -> (sent: UInt64, received: UInt64) {
        let range = monitor.chosenRange
        return monitor.chart.reduce((sent: UInt64(0), received: UInt64(0))) { sum, bucket in
            if let range, bucket.start < range.start || bucket.start >= range.end { return sum }
            return (sum.sent + bucket.counts.sent, sum.received + bucket.counts.received)
        }
    }

    /// The chart's pages, and the page shown when the Map view's time menu chose one between them (2 minutes, 5 hours,
    /// 3 days), so the picker always shows which.
    private var pagePicker: some View {
        let pages = ChartPage.allCases.filter { ChartPage.steps.contains($0) || $0 == monitor.page }
        return Picker("Page", selection: Binding(get: { monitor.page }, set: { monitor.page = $0; monitor.jumpToNow() })) {
            ForEach(pages, id: \.self) { Text($0.title).tag($0) }
        }
    }

    /// The row over the chart: the page, back, forward and Now, and the page's time and totals (`showsTime` nil: none).
    private func header(pagesSideBySide: Bool, showsTime: Bool?) -> some View {
        HStack(spacing: 8) {
            Group {
                if pagesSideBySide { pagePicker.pickerStyle(.segmented) } else { pagePicker.pickerStyle(.menu) }
            }
            .labelsHidden()
            .controlSize(.small)
            .fixedSize()
            .help("How much time the chart shows")
            IconButton(symbol: "chevron.left", help: "Back a Page (⌘-click: the First Page)", size: 24, iconSize: 11.5, isDisabled: !monitor.canGoBack) {
                if NSEvent.modifierFlags.contains(.command) { monitor.jumpToFirstPage() } else { monitor.pageBack() }
            }
            IconButton(symbol: "chevron.right", help: "Forward a Page (⌘-click: the Last Page)", size: 24, iconSize: 11.5,
                       isDisabled: monitor.pageEnd == nil) {
                if NSEvent.modifierFlags.contains(.command) { monitor.jumpToNow() } else { monitor.pageForward() }
            }
            BarButton(title: "Now", help: "Back to now", isDisabled: monitor.pageEnd == nil && monitor.chosenRange == nil) { monitor.jumpToNow() }
                .fixedSize()
            Spacer(minLength: 8)
            if let showsTime { rangeText(showsTime: showsTime) }
        }
    }

    @ViewBuilder private func rangeText(showsTime: Bool) -> some View {
        if let range = monitor.chosenRange {
            HStack(spacing: 4) {
                Text(Self.describe(range)).font(.gd(11.5, .medium)).foregroundStyle(Theme.accentText)
                IconButton(symbol: "xmark.circle.fill", help: "Clear the Chosen Range", size: 20, iconSize: 11, tint: Theme.textTertiary) {
                    monitor.chosenRange = nil
                }
            }
        } else {
            let sent = monitor.chart.reduce(0) { $0 + $1.counts.sent }, received = monitor.chart.reduce(0) { $0 + $1.counts.received }
            HStack(spacing: 10) {
                if showsTime {
                    Text(monitor.pageEnd == nil ? "Last \(monitor.page.title.lowercased())" : Self.describe(monitor.page.interval(endingAt: monitor.pageEnd)))
                        .font(.gd(11.5)).foregroundStyle(Theme.textSecondary)
                }
                if option.isDown {
                    // Holding ⌥: the page's average rates, as the bars show rates.
                    let seconds = max(1, monitor.page.duration)
                    RateFigure(symbol: "arrow.up", label: "Sent", text: ChartText.bytes(UInt64(Double(sent) / seconds)) + "/s", color: Theme.sent)
                    RateFigure(symbol: "arrow.down", label: "Received", text: ChartText.bytes(UInt64(Double(received) / seconds)) + "/s",
                               color: Theme.received)
                } else {
                    TrafficFigure(symbol: "arrow.up", label: "Sent", bytes: sent, color: Theme.sent)
                    TrafficFigure(symbol: "arrow.down", label: "Received", bytes: received, color: Theme.received)
                }
            }
            .fixedSize()
            .help("Drag across the chart to see only that time; hold ⌥ for data per second")
        }
    }

    static func describe(_ range: DateInterval) -> String {
        let sameDay = Calendar.current.isDate(range.start, inSameDayAs: range.end.addingTimeInterval(-1))
        if sameDay {
            let day = Calendar.current.isDateInToday(range.start) ? "Today" : range.start.formatted(.dateTime.day().month(.abbreviated))
            return "\(day) \(range.start.formatted(date: .omitted, time: .shortened))–\(range.end.formatted(date: .omitted, time: .shortened))"
        }
        return "\(range.start.formatted(.dateTime.day().month(.abbreviated).hour().minute())) – \(range.end.formatted(.dateTime.day().month(.abbreviated).hour().minute()))"
    }
}

/// An average rate with its arrow, as the chart's figures show while ⌥ is held.
private struct RateFigure: View {
    let symbol: String
    let label: String
    let text: String
    let color: Color

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: symbol).font(.system(size: 10, weight: .bold)).foregroundStyle(color)
            Text(text).font(.gd(12)).foregroundStyle(Theme.textSecondary).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label) \(text) on average")
    }
}

/// What the list shows: which way, what was decided (or told about), the local network, other people's connections and
/// network extensions'; From Now; how it's arranged; and the log under the list.
struct MonitorFilterBar: View {
    let monitor: MonitorModel
    let settings: AppSettings

    var body: some View {
        HStack(spacing: 8) {
            Picker("Direction", selection: Binding(get: { monitor.direction }, set: { monitor.direction = $0 })) {
                Text("Both Ways").tag(FlowDirection?.none)
                Text("Outgoing").tag(FlowDirection?.some(.outgoing))
                Text("Incoming").tag(FlowDirection?.some(.incoming))
            }
            .labelsHidden()
            .fixedSize()
            .help("Connections made by this Mac, by other computers, or both")
            Picker("Verdict", selection: Binding(get: { monitor.verdict }, set: { monitor.verdict = $0 })) {
                ForEach(VerdictFilter.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
            .help("Only allowed connections, only denied ones, those decided by rules to review, or those a rule plays a sound or shows a notification for")
            Menu {
                Toggle("Local Network", isOn: Binding(get: { monitor.showsLocalNetwork }, set: { monitor.showsLocalNetwork = $0 }))
                Toggle("Other Users’ Connections", isOn: Binding(get: { monitor.showsOtherUsers }, set: { monitor.showsOtherUsers = $0 }))
                Toggle("Network Extensions’ Traffic", isOn: Binding(get: { monitor.showsNetworkExtensions }, set: { monitor.showsNetworkExtensions = $0 }))
            } label: {
                Text(showTitle)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Show or hide connections to the local network, those of other people logged in to this Mac, and those of VPN, proxy and filter extensions, which mostly carry other apps’ traffic again")
            if let since = monitor.fromNow {
                FromNowCapsule(since: since) { monitor.showAll() }
            }
            Spacer(minLength: 6)
            Picker("Group By", selection: Binding(get: { monitor.grouping }, set: { monitor.grouping = $0; settings.grouping = $0 })) {
                ForEach(TrafficGrouping.allCases, id: \.self) { Text("By \($0.title)").tag($0) }
            }
            .labelsHidden()
            .fixedSize()
            .help("Arrange the list by app, by domain or by country")
            BarDivider()
            // Labelled while there's room, icons alone when the window is narrow.
            ViewThatFits(in: .horizontal) {
                drawerButtons(labelled: true)
                drawerButtons(labelled: false)
            }
        }
        .font(.gd(12))
        .controlSize(.small)
        .padding(.horizontal, 14)
        .frame(height: 34)
        .background(Theme.bar)
        .overlay(alignment: .top) { Rectangle().fill(Theme.divider).frame(height: 1) }
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.divider).frame(height: 1) }
    }

    /// The Show menu's title: what it hides, if anything.
    private var showTitle: String {
        let hidden = [monitor.showsOtherUsers ? nil : "Only Mine",
                      monitor.showsLocalNetwork ? nil : "No Local",
                      monitor.showsNetworkExtensions ? nil : "No Extensions"].compactMap { $0 }
        switch hidden.count {
        case 0: return "Show: All"
        case 1 where !monitor.showsLocalNetwork: return "Show: No Local Network"
        default: return "Show: " + hidden.joined(separator: ", ")
        }
    }

    /// The drawer's button: the log, shown or hidden.
    @ViewBuilder private func drawerButtons(labelled: Bool) -> some View {
        let help = "Show or Hide the Log (⌘L)"
        if labelled {
            BarButton(title: DrawerTab.log.title, symbol: "list.bullet.rectangle", help: help, isOn: settings.drawer == .log) { toggle(.log) }
                .fixedSize()
        } else {
            BarButton(title: nil, symbol: "list.bullet.rectangle", help: help, isOn: settings.drawer == .log) { toggle(.log) }
                .fixedSize()
        }
    }

    private func toggle(_ tab: DrawerTab) {
        settings.drawer = settings.drawer == tab ? nil : tab
    }
}

/// The filter bar's word that only what happened since From Now is listed, with Show All.
private struct FromNowCapsule: View {
    let since: Date
    let showAll: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "stopwatch").font(.system(size: 10.5, weight: .semibold)).accessibilityHidden(true)
            Text("Since \(since.formatted(date: .omitted, time: .standard))").font(.gd(11.5, .medium)).monospacedDigit()
            Button(action: showAll) {
                Image(systemName: "xmark.circle.fill").font(.system(size: 11))
            }
            .buttonStyle(.plain)
            .help("Show All: everything listed again (⌘K)")
            .accessibilityLabel("Show All")
        }
        .foregroundStyle(Theme.accentText)
        .padding(.horizontal, 8)
        .frame(height: 22)
        .background(Capsule().fill(Theme.accent.opacity(Theme.badgeTint)))
        .fixedSize()
        .help("From Now: only what happened since \(since.formatted(date: .omitted, time: .standard)) is listed")
        .accessibilityElement(children: .contain)
        .accessibilityLabel("From Now, since \(since.formatted(date: .omitted, time: .standard))")
    }
}
