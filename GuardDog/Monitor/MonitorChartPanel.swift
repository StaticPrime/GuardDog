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

    /// Details: the chart on a card on the backdrop, its page, back, forward and Now over it as frosted controls.
    private var fullBody: some View {
        VStack(spacing: 8) {
            // The pages side by side, with the page's time and totals while there's room, then the totals alone, then
            // neither; in a window too narrow even for that, the pages as a menu.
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
                .frame(height: 100)
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .backdropCard(radius: WindowChromeMetrics.panelRadius)
        .padding(.bottom, 10)
        .onBackdrop()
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
    private var pages: [ChartPage] {
        ChartPage.allCases.filter { ChartPage.steps.contains($0) || $0 == monitor.page }
    }

    /// Shows a page, from now.
    private func show(_ page: ChartPage) {
        monitor.page = page
        monitor.jumpToNow()
    }

    /// The row over the chart: the page, back, forward and Now, and the page's time and totals (`showsTime` nil: none).
    private func header(pagesSideBySide: Bool, showsTime: Bool?) -> some View {
        HStack(spacing: 8) {
            Group {
                if pagesSideBySide {
                    FrostedSegments(label: "Page", choices: pages.map { ($0, $0.title) }, chosen: monitor.page, choose: show)
                } else {
                    PillMenu(title: monitor.page.title, label: "Page", help: "How much time the chart shows") {
                        NSMenu.choices(pages.map { ($0, $0.title) }, chosen: monitor.page, choose: show)
                    }
                }
            }
            .help("How much time the chart shows")
            IconButton(symbol: "chevron.left", help: "Back a Page (⌘-click: the First Page)", size: 26, iconSize: 11.5, isDisabled: !monitor.canGoBack) {
                if NSEvent.modifierFlags.contains(.command) { monitor.jumpToFirstPage() } else { monitor.pageBack() }
            }
            IconButton(symbol: "chevron.right", help: "Forward a Page (⌘-click: the Last Page)", size: 26, iconSize: 11.5,
                       isDisabled: monitor.pageEnd == nil) {
                if NSEvent.modifierFlags.contains(.command) { monitor.jumpToNow() } else { monitor.pageForward() }
            }
            // Now only once there's somewhere to come back from.
            if monitor.pageEnd != nil || monitor.chosenRange != nil {
                BarButton(title: "Now", help: "Back to now") { monitor.jumpToNow() }
                    .fixedSize()
            }
            Spacer(minLength: 8)
            if let showsTime { rangeText(showsTime: showsTime) }
        }
    }

    /// The range dragged across the chart, with ✕ to clear it; else the page's time and what was sent and received in
    /// it, in white on the card.
    @ViewBuilder private func rangeText(showsTime: Bool) -> some View {
        if let range = monitor.chosenRange {
            HStack(spacing: 4) {
                Text(Self.describe(range)).font(.gd(12, .semibold)).foregroundStyle(Theme.onBackdropAccent)
                IconButton(symbol: "xmark", help: "Clear the Chosen Range", size: 22, iconSize: 9.5) {
                    monitor.chosenRange = nil
                }
            }
        } else {
            let sent = monitor.chart.reduce(0) { $0 + $1.counts.sent }, received = monitor.chart.reduce(0) { $0 + $1.counts.received }
            HStack(spacing: 12) {
                if showsTime {
                    Text(monitor.pageEnd == nil ? "Last \(monitor.page.title.lowercased())" : Self.describe(monitor.page.interval(endingAt: monitor.pageEnd)))
                        .font(.gd(12)).foregroundStyle(Theme.onBackdropSecondary)
                }
                if option.isDown {
                    // Holding ⌥: the page's average rates, as the bars show rates.
                    let seconds = max(1, monitor.page.duration)
                    ChartFigure(symbol: "arrow.up", label: "Sent", text: ChartText.bytes(UInt64(Double(sent) / seconds)) + "/s",
                                color: TrafficChart.backdropSent, spoken: " on average")
                    ChartFigure(symbol: "arrow.down", label: "Received", text: ChartText.bytes(UInt64(Double(received) / seconds)) + "/s",
                                color: TrafficChart.backdropReceived, spoken: " on average")
                } else {
                    ChartFigure(symbol: "arrow.up", label: "Sent", text: ByteText.string(sent), color: TrafficChart.backdropSent)
                    ChartFigure(symbol: "arrow.down", label: "Received", text: ByteText.string(received), color: TrafficChart.backdropReceived)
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

/// An amount over the chart, on its card: sent or received in the time shown (or, while ⌥ is held, on average a second),
/// its arrow in the bars' colour and the figure in white.
private struct ChartFigure: View {
    let symbol: String
    let label: String
    let text: String
    let color: Color
    /// What VoiceOver hears after the figure.
    var spoken = ""

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: symbol).font(.system(size: 10, weight: .bold)).foregroundStyle(color)
            Text(text).font(.system(size: 13, weight: .semibold, design: .rounded)).foregroundStyle(Theme.onBackdrop).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label) \(text)\(spoken)")
    }
}

/// What the list shows, as frosted pills on the backdrop between the chart and the list: which way, what was decided
/// (or told about), the local network, other people's connections and network extensions'; From Now; how it's
/// arranged; and the log under the list. Each pill opens its menu.
struct MonitorFilterBar: View {
    let monitor: MonitorModel
    let settings: AppSettings

    var body: some View {
        HStack(spacing: 8) {
            PillMenu(title: directionTitle, label: "Direction", help: "Connections made by this Mac, by other computers, or both") {
                NSMenu.choices([(FlowDirection?.none, "Both Ways"), (.some(.outgoing), "Outgoing"), (.some(.incoming), "Incoming")],
                               chosen: monitor.direction) { monitor.direction = $0 }
            }
            PillMenu(title: monitor.verdict.title, label: "Verdict",
                     help: "Only allowed connections, only denied ones, those decided by rules to review, or those a rule plays a sound or shows a notification for") {
                NSMenu.choices(VerdictFilter.allCases.map { ($0, $0.title) }, chosen: monitor.verdict) { monitor.verdict = $0 }
            }
            PillMenu(title: showTitle, label: "Show",
                     help: "Show or hide connections to the local network, those of other people logged in to this Mac, and those of VPN, proxy and filter extensions, which mostly carry other apps’ traffic again") {
                showMenu
            }
            if let since = monitor.fromNow {
                FromNowCapsule(since: since) { monitor.showAll() }
            }
            Spacer(minLength: 6)
            PillMenu(title: "By \(monitor.grouping.title)", label: "Group By", help: "Arrange the list by app, by domain or by country") {
                NSMenu.choices(TrafficGrouping.allCases.map { ($0, "By \($0.title)") }, chosen: monitor.grouping) { grouping in
                    monitor.grouping = grouping
                    settings.grouping = grouping
                }
            }
            // Labelled while there's room, the symbol alone when the window is narrow.
            ViewThatFits(in: .horizontal) {
                logButton(labelled: true)
                logButton(labelled: false)
            }
        }
        .padding(.bottom, 10)
        .onBackdrop()
    }

    private var directionTitle: String {
        switch monitor.direction {
        case nil: "Both Ways"
        case .outgoing?: "Outgoing"
        case .incoming?: "Incoming"
        }
    }

    /// The Show menu: a tick for each kind of connection listed.
    private var showMenu: NSMenu {
        let menu = NSMenu()
        let toggles: [(String, Bool, (Bool) -> Void)] = [
            ("Local Network", monitor.showsLocalNetwork, { monitor.showsLocalNetwork = $0 }),
            ("Other Users’ Connections", monitor.showsOtherUsers, { monitor.showsOtherUsers = $0 }),
            ("Network Extensions’ Traffic", monitor.showsNetworkExtensions, { monitor.showsNetworkExtensions = $0 }),
        ]
        for (title, isOn, set) in toggles {
            let item = closureMenuItem(title) { set(!isOn) }
            item.state = isOn ? .on : .off
            menu.addItem(item)
        }
        return menu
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

    /// The drawer's button: the log, shown or hidden, lit while it shows.
    private func logButton(labelled: Bool) -> some View {
        let isOn = settings.drawer == .log
        return Button { toggle(.log) } label: {
            HStack(spacing: 5) {
                Image(systemName: "list.bullet.rectangle").font(.system(size: 12, weight: .semibold))
                if labelled { Text(DrawerTab.log.title).lineLimit(1) }
            }
            .pillLabel(narrow: !labelled)
        }
        .buttonStyle(FrostedButtonStyle(isOn: isOn))
        .fixedSize()
        .help("Show or Hide the Log (⌘L)")
        .accessibilityLabel(DrawerTab.log.title)
        // Its light says it's on; VoiceOver hears it as chosen.
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func toggle(_ tab: DrawerTab) {
        settings.drawer = settings.drawer == tab ? nil : tab
    }
}

/// The filter bar's word that only what happened since From Now is listed, with Show All: a frosted capsule, its
/// stopwatch in the orange for words on a backdrop (4.6:1 or better on the frosting).
private struct FromNowCapsule: View {
    let since: Date
    let showAll: () -> Void

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "stopwatch").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.onBackdropAccent)
                .accessibilityHidden(true)
            Text("Since \(since.formatted(date: .omitted, time: .standard))").font(.gd(12, .semibold)).monospacedDigit()
            Button(action: showAll) {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                    .frame(width: 18, height: 18)
                    .background(Circle().fill(.white.opacity(0.16)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Show All: everything listed again (⌘K)")
            .accessibilityLabel("Show All")
        }
        .foregroundStyle(Theme.onBackdrop)
        .padding(.leading, 10)
        .padding(.trailing, 5)
        .frame(height: 28)
        .background {
            Capsule().fill(.white.opacity(0.1))
            Capsule().strokeBorder(.white.opacity(0.22))
        }
        .fixedSize()
        .help("From Now: only what happened since \(since.formatted(date: .omitted, time: .standard)) is listed")
        .accessibilityElement(children: .contain)
        .accessibilityLabel("From Now, since \(since.formatted(date: .omitted, time: .standard))")
    }
}

// MARK: - Frosted controls

extension View {
    /// What a frosted pill holds: white words a step smaller than the page's, 28 points tall.
    fileprivate func pillLabel(narrow: Bool = false) -> some View {
        font(.gd(12, .semibold))
            .padding(.horizontal, narrow ? 8 : 11)
            .frame(height: 28)
            .contentShape(Rectangle())
    }
}

/// A choice of a few, on the backdrop: frosted segments side by side, the one chosen in white with dark words (17:1);
/// the others' white words read at 4.5:1 or better on the frosting, as a frosted pill's do. VoiceOver hears a segmented
/// picker.
private struct FrostedSegments<Choice: Hashable>: View {
    let label: String
    let choices: [(Choice, String)]
    let chosen: Choice
    let choose: (Choice) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var lit

    var body: some View {
        HStack(spacing: 1) {
            ForEach(choices, id: \.0) { choice, title in
                let isChosen = choice == chosen
                Button { choose(choice) } label: {
                    Text(title)
                        .font(.gd(12, .semibold))
                        .foregroundStyle(isChosen ? Theme.pawInk : Theme.onBackdrop)
                        .lineLimit(1)
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                        .background {
                            if isChosen { Capsule().fill(.white).matchedGeometryEffect(id: "lit", in: lit) }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background {
            Capsule().fill(.white.opacity(0.1))
            Capsule().strokeBorder(.white.opacity(0.22))
        }
        .fixedSize()
        .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: chosen)
        .accessibilityRepresentation {
            Picker(label, selection: Binding(get: { chosen }, set: { choose($0) })) {
                ForEach(choices, id: \.0) { Text($0.1).tag($0.0) }
            }
            .pickerStyle(.segmented)
        }
    }
}

/// A frosted pill on the backdrop that opens a menu just under it, with what's chosen in its words and a chevron.
/// The menu is AppKit's, made as it opens, so its ticks are always up to date.
private struct PillMenu: View {
    let title: String
    /// What VoiceOver calls it; it hears the title as its value.
    let label: String
    let help: String
    let menu: () -> NSMenu
    @State private var anchor = MenuAnchor()

    var body: some View {
        Button { anchor.popUp(menu()) } label: {
            HStack(spacing: 5) {
                Text(title).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 8.5, weight: .bold)).accessibilityHidden(true)
            }
            .pillLabel()
        }
        .buttonStyle(FrostedButtonStyle())
        .background(MenuAnchorView(anchor: anchor))
        .fixedSize()
        .help(help)
        .accessibilityLabel(label)
        .accessibilityValue(title)
        .accessibilityHint("Opens a menu")
    }
}

/// Where a pill's menu opens: the AppKit view behind the pill.
@MainActor
private final class MenuAnchor {
    weak var view: NSView?

    /// The menu, its top just under the pill, its left edge at the pill's.
    func popUp(_ menu: NSMenu) {
        guard let view else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.isFlipped ? view.bounds.height + 4 : -4), in: view)
    }
}

private struct MenuAnchorView: NSViewRepresentable {
    let anchor: MenuAnchor

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        anchor.view = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        anchor.view = view
    }
}

private extension NSMenu {
    /// A menu of choices, the one chosen ticked.
    static func choices<Choice: Equatable>(_ choices: [(Choice, String)], chosen: Choice, choose: @escaping (Choice) -> Void) -> NSMenu {
        let menu = NSMenu()
        for (choice, title) in choices {
            let item = closureMenuItem(title) { choose(choice) }
            item.state = choice == chosen ? .on : .off
            menu.addItem(item)
        }
        return menu
    }
}
