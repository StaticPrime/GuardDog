#if DEBUG
import AppKit
import GuardDogKit
import SwiftUI

/// The Monitor's Statistics, with the sample's history: the figures agree with what the Monitor lists for the same time,
/// the busiest app is the one with the most traffic, another range is asked for and remembered (and only ranges the
/// history fills are offered), the app the Monitor is focused on and the search narrow them, nothing to show says so, a
/// click on an app, a town or a country goes to Details or the map, and VoiceOver hears the range, the figures, every
/// chart and the busiest. What it changed is put back as it was.
extension SelfTest {
    static func checkStatistics(_ app: AppModel, _ controller: MainWindowController) async {
        let monitor = app.monitor
        let settings = app.settings
        let before = StatisticsTestState(app)
        monitor.direction = nil
        monitor.verdict = .all
        monitor.showsLocalNetwork = true
        monitor.showsOtherUsers = true
        monitor.showsNetworkExtensions = true
        monitor.sidebar = .allConnections
        monitor.search = ""
        monitor.mapPlaces = []
        monitor.selections = []
        settings.statisticsRange = .day
        // SwiftUI makes the elements VoiceOver reads only once an assistive app asks for them: as VoiceOver would.
        let heardAlready = asksLikeVoiceOver(true)
        defer {
            before.restore(app)
            asksLikeVoiceOver(heardAlready)
        }

        // A range chosen is remembered; the last 24 hours until one is.
        let suite = "GuardDog Statistics \(UUID().uuidString)"
        if let defaults = UserDefaults(suiteName: suite) {
            let fresh = AppSettings(defaults: defaults, helperDefaults: defaults)
            let first = fresh.statisticsRange
            fresh.statisticsRange = .week
            check("the statistics show the last 24 hours until another range is chosen, which is remembered",
                  first == .day && AppSettings(defaults: defaults, helperDefaults: defaults).statisticsRange == .week)
            defaults.removePersistentDomain(forName: suite)
        }

        await showLayout(.statistics, app, controller)
        let model = app.statistics
        let wantsDay = { model.shown == StatisticsModel.Inputs(range: .day, app: nil, search: "", hidesOtherUsers: false) && model.statistics != nil }
        guard await waitFor(10, wantsDay), let day = model.statistics else {
            check("the statistics of the last 24 hours come from the sample’s history", false, model.problem ?? "no answer")
            return
        }
        check("the last 24 hours: a bar for each hour, the last one going on now",
              day.bars.count == 24 && day.bars.allSatisfy { $0.interval.duration == 3_600 } && day.bars.last?.interval.contains(day.span.now) == true,
              "\(day.bars.count) bars")
        check("…with traffic, connections, apps, hosts, countries and towns from the sample’s history",
              day.figures.sent > 0 && day.figures.received > 0 && day.figures.connections > 0 && day.figures.apps >= 3 && day.figures.hosts >= 3
                  && day.figures.countries >= 2 && day.figures.places >= 2, "\(day.figures)")
        check("…and the busiest apps, domains, countries, towns and ports",
              !day.apps.top.isEmpty && !day.domains.top.isEmpty && !day.countries.top.isEmpty && !day.places.top.isEmpty && !day.services.top.isEmpty)
        check("…with https among the ports", day.services.top.contains { $0.port == 443 && $0.transport == .tcp && $0.name == "https" },
              day.services.top.map(\.id).joined(separator: ", "))

        // The figures agree with what the Monitor lists for the same time, and the bars add up to them. (The sample
        // adds traffic every second: they're asked for again until no second passes between the answers.)
        var agreed = false
        var detail = ""
        for _ in 0..<8 where !agreed {
            let loads = model.loads
            model.reload()
            guard await waitFor(5, { model.loads > loads }), let statistics = model.statistics else { break }
            monitor.chosenRange = statistics.span.interval
            monitor.reloadHistory()
            guard await waitFor(5, { monitor.showsHistory && !monitor.isLoadingHistory }) else { break }
            let figures = statistics.figures
            let bars = statistics.bars.reduce(HistoryCounts()) { $0 + $1.counts }
            let busiest = busiestApp(monitor.hosts)
            agreed = monitor.totals.sent == figures.sent && monitor.totals.received == figures.received && monitor.connectionCount == figures.connections
                && bars.sent == figures.sent && bars.received == figures.received && bars.connections == figures.connections && bars.denied == figures.denied
                && busiest != nil && statistics.apps.top.first?.id == busiest
            detail = "statistics \(figures.sent)/\(figures.received)/\(figures.connections), bars \(bars.sent)/\(bars.received)/\(bars.connections), "
                + "Monitor \(monitor.totals.sent)/\(monitor.totals.received)/\(monitor.connectionCount), busiest \(busiest ?? "none") or "
                + (statistics.apps.top.first?.id ?? "none")
        }
        check("the figures agree with what the Monitor lists for the same time, the bars add up to them, and the busiest app is the one with the most traffic",
              agreed, detail)
        monitor.chosenRange = nil

        // Another range.
        model.range = .hour
        check("choosing the last hour asks for it: a bar for each minute, and it’s remembered",
              await waitFor(5) { model.shown?.range == .hour && model.statistics?.bars.count == 60 } && settings.statisticsRange == .hour,
              "\(model.statistics?.bars.count ?? 0) bars")
        model.range = .week
        check("the last 7 days: a bar for each quarter of a day, and an average day hour by hour, from the days with traffic",
              await waitFor(8) { model.shown?.range == .week && model.statistics?.bars.count == 28 && model.statistics?.hoursOfDay.count == 24 }
                  && (model.statistics?.activeDays ?? 0) >= 5 && model.statistics?.busiestHour != nil,
              "\(model.statistics?.bars.count ?? 0) bars, \(model.statistics?.activeDays ?? 0) days")
        let retention = app.state.settings.historyRetention.days
        check("only ranges the history Settings keeps fills are offered", model.ranges == StatisticsRange.available(keeping: retention)
              && (retention >= 365) == model.ranges.contains(.year), model.ranges.map(\.rawValue).joined(separator: ", "))
        if retention < 365 {
            settings.statisticsRange = .year
            check("a range longer than the history is kept shows as the longest one it fills", model.range == StatisticsRange.year.limited(keeping: retention)
                  && model.range != .year, model.range.rawValue)
        }
        model.range = .day
        guard await waitFor(5, wantsDay) else {
            check("back to the last 24 hours", false)
            return
        }

        // The app the Monitor is focused on, and the search.
        let safari = SampleTraffic.safari.key
        monitor.sidebar = .app(safari)
        check("focused on Safari, the statistics are Safari’s alone",
              await waitFor(5) { model.shown?.app == safari && model.statistics?.figures.apps == 1 && model.statistics?.apps.top.first?.id == safari }
                  && (model.statistics?.figures.received ?? .max) < day.figures.received,
              "\(model.statistics?.figures.apps ?? 0) apps")
        monitor.sidebar = .allConnections
        monitor.search = "country:ch"
        check("the search narrows them too: country:ch leaves Switzerland’s hosts, in the charts as well",
              await waitFor(5) { model.shown?.search == "country:ch" && model.statistics?.countries.top.map(\.id) == ["CH"] }
                  && (model.statistics?.bars.reduce(0) { $0 + $1.counts.received } ?? 0) < day.bars.reduce(0) { $0 + $1.counts.received },
              model.statistics?.countries.top.map(\.id).joined(separator: ", ") ?? "")
        let nothing = "no-such-host-\(UUID().uuidString.prefix(6).lowercased())"
        monitor.search = nothing
        let host = controller.content.statisticsHost
        let empty = await waitFor(5) { model.shown?.search == nothing && model.statistics?.isEmpty == true }
        let saysSo = await waitFor(3) { host.map { heard(in: $0).contains { spoken($0).text == "No Connections" } } ?? false }
        let noCharts = host.map { !heard(in: $0).contains { spoken($0).label == "Traffic chart" } } ?? false
        check("nothing matching says so, in place of the charts", empty && saysSo && noCharts,
              host.map { heardTexts(in: $0).prefix(12).joined(separator: " | ") } ?? "no view")
        monitor.search = ""
        guard await waitFor(5, wantsDay), let shown = model.statistics, let host else {
            check("the statistics come back with every connection", false)
            return
        }

        // VoiceOver: the range, the figures, every chart with its summary and its series, the busiest as buttons.
        _ = await waitFor(3) { heard(in: host).contains { spoken($0).label == "Traffic chart" } }
        let elements = heard(in: host)
        let named = { (label: String) in elements.first { spoken($0).label == label } }
        let role = { (element: AnyObject?) in (element?.accessibilityRole?() ?? nil)?.rawValue ?? "" }
        let picker = named("Time range")
        check("VoiceOver hears the time range, as the one chosen", picker != nil && elements.contains { spoken($0).text.contains("Last 24 Hours") },
              heardTexts(in: host).prefix(10).joined(separator: " | "))
        let sent = ByteText.string(shown.figures.sent)
        check("…the figures, each with its title", elements.contains { spoken($0).text.contains("Sent") && spoken($0).text.contains(sent) }
                  && elements.contains { spoken($0).text.contains("Countries") },
              "Sent \(sent): " + heardTexts(in: host).filter { $0.contains("Sent") }.prefix(3).joined(separator: " | "))
        let trafficChart = named("Traffic chart"), connectionsChart = named("Connections chart")
        let summaries = (trafficChart.map(spoken)?.value ?? "", connectionsChart.map(spoken)?.value ?? "")
        check("…the traffic and the connections charts, each an image with a summary",
              summaries.0.contains("sent") && summaries.1.contains("allowed")
                  && [trafficChart, connectionsChart].allSatisfy { role($0) == NSAccessibility.Role.image.rawValue },
              "\(role(trafficChart)) \(summaries.0) / \(role(connectionsChart)) \(summaries.1)")
        let traffic = chartDescriptor(trafficChart), connections = chartDescriptor(connectionsChart)
        check("…whose descriptors have a category for each bar and series for sent and received, allowed and denied",
              (traffic?.xAxis as? AXCategoricalDataAxisDescriptor)?.categoryOrder.count == shown.bars.count
                  && traffic?.series.map(\.name) == ["Sent", "Received"] && traffic?.series.allSatisfy { $0.dataPoints.count == shown.bars.count } == true
                  && connections?.series.map(\.name) == ["Allowed", "Denied"],
              "\(traffic?.series.map(\.name) ?? []) \(connections?.series.map(\.name) ?? [])")
        let topDomain = shown.domains.top.first?.id ?? ""
        let domainValue = named(topDomain).map(spoken)?.value ?? ""
        check("…the busiest domain, with its traffic", domainValue.contains("sent"), "\(topDomain): \(domainValue)")
        let topApp = shown.apps.top.first.map { model.name(of: $0.id) } ?? ""
        let appRow = named(topApp)
        let appValue = appRow.map(spoken)?.value ?? ""
        check("…the busiest app as a button, with its traffic",
              role(appRow) == NSAccessibility.Role.button.rawValue && appValue.contains("sent"), "\(topApp): \(role(appRow)) \(appValue)")

        // A click on the busiest app: Details, focused on it, over the last 24 hours.
        let topKey = shown.apps.top.first?.id ?? ""
        let pressed = appRow?.accessibilityPerformPress?() ?? false
        if !pressed { model.showApp(topKey) }
        check("a click on an app shows its connections in Details, over the last 24 hours",
              await waitFor(6) { settings.monitorLayout == .details && monitor.sidebar == .app(topKey) && monitor.page == .day && monitor.pageEnd == nil },
              "pressed \(pressed), \(settings.monitorLayout), \(monitor.sidebar), \(monitor.page)")
        monitor.sidebar = .allConnections
        await showLayout(.statistics, app, controller)

        // A town, then a country: the map, with its places chosen.
        if let town = shown.places.top.first?.id {
            model.showPlace(town)
            check("a click on a town shows it on the map", await waitFor { settings.monitorLayout == .map && monitor.mapPlaces == [town] },
                  "\(settings.monitorLayout), \(monitor.mapPlaces)")
            monitor.mapPlaces = []
            await showLayout(.statistics, app, controller)
        }
        if let country = shown.countries.top.first?.id {
            let places = shown.countryPlaces[country] ?? []
            model.showCountry(country)
            check("a click on a country chooses its places on the map", await waitFor { settings.monitorLayout == .map && monitor.mapPlaces == places }
                  && !places.isEmpty && places.allSatisfy { key in monitor.mapHosts.contains { $0.mapLocation?.key == key } || key.hasPrefix("country:") },
                  "\(country): \(places.sorted().joined(separator: ", "))")
            monitor.mapPlaces = []
        }
    }

    /// The app with the most traffic (then the most connections, then the first key): as the statistics rank them.
    private static func busiestApp(_ hosts: [HostSummary]) -> String? {
        var traffic: [String: UInt64] = [:], connections: [String: Int] = [:]
        for host in hosts {
            traffic[host.app, default: 0] += host.sent + host.received
            connections[host.app, default: 0] += host.totalConnections
        }
        return traffic.keys.filter { traffic[$0, default: 0] > 0 }.min { a, b in
            let (ta, tb) = (traffic[a, default: 0], traffic[b, default: 0])
            if ta != tb { return ta > tb }
            let (ca, cb) = (connections[a, default: 0], connections[b, default: 0])
            if ca != cb { return ca > cb }
            return a < b
        }
    }

    /// Turns on what VoiceOver turns on when it starts, or back off; says whether it was on. (SwiftUI makes the elements
    /// VoiceOver reads only once an assistive app asks the app for them.)
    @discardableResult
    static func asksLikeVoiceOver(_ on: Bool) -> Bool {
        let app = NSApplication.shared
        let attribute = "AXEnhancedUserInterface"
        let getter = NSSelectorFromString("accessibilityEnhancedUserInterfaceAttribute")
        let setter = NSSelectorFromString("accessibilitySetValue:forAttribute:")
        let was = app.responds(to: getter) && (app.value(forKey: NSStringFromSelector(getter)) as? NSNumber)?.boolValue == true
        if app.responds(to: setter) { _ = app.perform(setter, with: NSNumber(value: on), with: attribute) }
        return was
    }

    /// Every element VoiceOver finds in a view, depth first. (SwiftUI's elements answer VoiceOver's questions without
    /// saying they're `NSAccessibility` elements: they're asked as objects.)
    static func heard(in view: NSView) -> [AnyObject] {
        view.layoutSubtreeIfNeeded()
        var found: [AnyObject] = []
        func walk(_ object: AnyObject, depth: Int) {
            guard depth < 60 else { return }
            found.append(object)
            for child in (object.accessibilityChildren?() ?? nil) ?? [] { walk(child as AnyObject, depth: depth + 1) }
        }
        walk(view, depth: 0)
        return found
    }

    /// What VoiceOver says for an element: its name, its value when that's words, and both together.
    static func spoken(_ element: AnyObject) -> (label: String, value: String, text: String) {
        let label = (element.accessibilityLabel?() ?? nil) ?? ""
        var value = ""
        if let object = element as? NSObject, object.responds(to: NSSelectorFromString("accessibilityValue")) {
            value = object.value(forKey: "accessibilityValue") as? String ?? ""
        }
        return (label, value, [label, value].filter { !$0.isEmpty }.joined(separator: ", "))
    }

    /// The chart VoiceOver offers for an element: its series, bar by bar, or as an audio graph.
    static func chartDescriptor(_ element: AnyObject?) -> AXChartDescriptor? {
        guard let object = element as? NSObject, object.responds(to: NSSelectorFromString("accessibilityChartDescriptor")) else { return nil }
        return object.value(forKey: "accessibilityChartDescriptor") as? AXChartDescriptor
    }

    /// The words VoiceOver reads in a view: for a check that fails.
    static func heardTexts(in view: NSView) -> [String] {
        heard(in: view).map { spoken($0).text }.filter { !$0.isEmpty }
    }
}

/// What the Statistics' checks change, to be put back.
@MainActor
private struct StatisticsTestState {
    let layout: MonitorLayout
    let page: ChartPage
    let pageEnd: Date?
    let chosenRange: DateInterval?
    let sidebar: SidebarItem
    let search: String
    let places: Set<String>
    let range: StatisticsRange
    let direction: FlowDirection?
    let verdict: VerdictFilter
    let showsLocalNetwork: Bool
    let showsOtherUsers: Bool
    let showsNetworkExtensions: Bool

    init(_ app: AppModel) {
        let monitor = app.monitor
        layout = app.settings.monitorLayout
        page = monitor.page
        pageEnd = monitor.pageEnd
        chosenRange = monitor.chosenRange
        sidebar = monitor.sidebar
        search = monitor.search
        places = monitor.mapPlaces
        range = app.settings.statisticsRange
        direction = monitor.direction
        verdict = monitor.verdict
        showsLocalNetwork = monitor.showsLocalNetwork
        showsOtherUsers = monitor.showsOtherUsers
        showsNetworkExtensions = monitor.showsNetworkExtensions
    }

    func restore(_ app: AppModel) {
        let monitor = app.monitor
        app.settings.statisticsRange = range
        app.settings.monitorLayout = layout
        monitor.search = search
        monitor.mapPlaces = places
        monitor.sidebar = sidebar
        monitor.direction = direction
        monitor.verdict = verdict
        monitor.showsLocalNetwork = showsLocalNetwork
        monitor.showsOtherUsers = showsOtherUsers
        monitor.showsNetworkExtensions = showsNetworkExtensions
        monitor.jumpToNow()
        monitor.page = page
        monitor.pageEnd = pageEnd
        monitor.chosenRange = chosenRange
    }
}
#endif
