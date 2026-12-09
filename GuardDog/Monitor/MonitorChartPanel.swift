import GuardDogKit
import SwiftUI

/// Above the list: the traffic chart, with its page (a minute to a year), back, forward and Now, and the range dragged
/// across it; then the filter bar.
struct MonitorChartPanel: View {
    let monitor: MonitorModel

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Picker("Page", selection: Binding(get: { monitor.page }, set: { monitor.page = $0; monitor.jumpToNow() })) {
                    ForEach(ChartPage.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
                .help("How much time the chart shows")
                IconButton(symbol: "chevron.left", help: "Back a Page", size: 24, iconSize: 11.5, isDisabled: !monitor.canGoBack) { monitor.pageBack() }
                IconButton(symbol: "chevron.right", help: "Forward a Page", size: 24, iconSize: 11.5, isDisabled: monitor.pageEnd == nil) {
                    monitor.pageForward()
                }
                BarButton(title: "Now", help: "Back to now", isDisabled: monitor.pageEnd == nil && monitor.chosenRange == nil) { monitor.jumpToNow() }
                    .fixedSize()
                Spacer(minLength: 8)
                // The page's time and totals while there's room, then the totals alone.
                ViewThatFits(in: .horizontal) {
                    rangeText(showsTime: true)
                    rangeText(showsTime: false)
                    Color.clear.frame(width: 0, height: 0)
                }
            }
            TrafficChart(buckets: monitor.chart, interval: monitor.page.interval(endingAt: monitor.pageEnd), step: monitor.page.step,
                         showsDenied: monitor.verdict == .denied,
                         range: Binding(get: { monitor.chosenRange }, set: { monitor.chosenRange = $0 }))
                .frame(height: 104)
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 6)
        .background(Theme.surface)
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
                TrafficFigure(symbol: "arrow.up", label: "Sent", bytes: sent, color: Theme.sent)
                TrafficFigure(symbol: "arrow.down", label: "Received", bytes: received, color: Theme.received)
            }
            .fixedSize()
            .help("Drag across the chart to see only that time")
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

/// What the list shows: which way, what was decided, the local network and other people's connections; how it's
/// arranged; and the drawer's map and log.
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
            .help("Only allowed connections, only denied ones, or those decided by rules to review")
            Menu {
                Toggle("Local Network", isOn: Binding(get: { monitor.showsLocalNetwork }, set: { monitor.showsLocalNetwork = $0 }))
                Toggle("Other Users’ Connections", isOn: Binding(get: { monitor.showsOtherUsers }, set: { monitor.showsOtherUsers = $0 }))
            } label: {
                Text(showTitle)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Show or hide connections to the local network, and those of other people logged in to this Mac")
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
        switch (monitor.showsLocalNetwork, monitor.showsOtherUsers) {
        case (true, true): "Show: All"
        case (false, true): "Show: No Local Network"
        case (true, false): "Show: Only Mine"
        case (false, false): "Show: Only Mine, No Local"
        }
    }

    private func drawerButtons(labelled: Bool) -> some View {
        HStack(spacing: 4) {
            ForEach(DrawerTab.allCases, id: \.self) { tab in
                let symbol = tab == .map ? "globe.europe.africa" : "list.bullet.rectangle"
                let help = tab == .map ? "Show or Hide the Map (⇧⌘M)" : "Show or Hide the Log (⌘L)"
                if labelled {
                    BarButton(title: tab.title, symbol: symbol, help: help, isOn: settings.drawer == tab) { toggle(tab) }
                        .fixedSize()
                } else {
                    BarButton(title: nil, symbol: symbol, help: help, isOn: settings.drawer == tab) { toggle(tab) }
                        .fixedSize()
                }
            }
        }
    }

    private func toggle(_ tab: DrawerTab) {
        settings.drawer = settings.drawer == tab ? nil : tab
    }
}
