#if DEBUG
import AppKit
import GuardDogKit

/// The Map view's list By Traffic: whatever starts sending or receiving goes to the top, as it happens; one that keeps
/// going keeps its place; the rest follow, the most recently busy first. By Amount of Data keeps the biggest first.
extension SelfTest {
    static func checkMapOrder(_ app: AppModel, _ controller: MainWindowController) async {
        checkTrafficRanking()

        let monitor = app.monitor
        let kept = (layout: app.settings.monitorLayout, sidebar: monitor.sidebar, search: monitor.search, direction: monitor.direction,
                    verdict: monitor.verdict, grouping: monitor.grouping, page: monitor.page)
        monitor.sidebar = .allConnections
        monitor.search = ""
        monitor.direction = nil
        monitor.verdict = .all
        monitor.grouping = .app
        monitor.mapPlaces = []
        monitor.selections = []
        monitor.showAll()
        monitor.page = .fiveMinutes
        monitor.jumpToNow()
        controller.showMapLayout(nil)
        if await waitFor(5, { mapPanel(controller).map { $0.rows.count > 2 } == true }), let panel = mapPanel(controller) {
            await checkOrderInPanel(app, panel)
        } else {
            check("the Map view’s panel lists apps to order", false)
        }
        mapPanel(controller)?.options.order = .traffic
        monitor.selections = []
        monitor.sidebar = kept.sidebar
        monitor.search = kept.search
        monitor.direction = kept.direction
        monitor.verdict = kept.verdict
        monitor.grouping = kept.grouping
        monitor.page = kept.page
        monitor.jumpToNow()
        app.settings.monitorLayout = kept.layout
    }

    /// How rows rank, second by second.
    private static func checkTrafficRanking() {
        let start = Date()
        var ranking = TrafficRanking()
        ranking.begin(now: start, live: true)
        _ = ranking.rank("streaming", last: start.addingTimeInterval(-1), bytes: 1_000)
        _ = ranking.rank("other", last: start.addingTimeInterval(-0.5), bytes: 500)
        ranking.end()
        // A second later: the stream goes on, something else starts, two others were busy a while ago.
        ranking.begin(now: start.addingTimeInterval(1), live: true)
        let streaming = ranking.rank("streaming", last: start.addingTimeInterval(0.99), bytes: 2_000)
        let started = ranking.rank("started", last: start.addingTimeInterval(0.5), bytes: 10)
        let other = ranking.rank("other", last: start.addingTimeInterval(0.6), bytes: 600)
        let longAgo = ranking.rank("long ago", last: start.addingTimeInterval(-30), bytes: 1_000_000)
        let lately = ranking.rank("lately", last: start.addingTimeInterval(-10), bytes: 5)
        ranking.end()
        check("By Traffic, what just started sending or receiving goes to the top, above what was busy already",
              started.precedes(streaming) == true && started.precedes(other) == true)
        check("…what keeps busy keeps its place, rather than coming back up with each report of it",
              streaming.busySince == start.addingTimeInterval(-1) && other.precedes(streaming) == true,
              "\(String(describing: streaming.busySince)) and \(String(describing: other.busySince))")
        check("…then the rest, the most recently busy first, however much data they moved",
              other.precedes(lately) == true && lately.precedes(longAgo) == true)

        // Quiet for longer than a pause between reports, then busy again: back to the top.
        ranking.begin(now: start.addingTimeInterval(10), live: true)
        _ = ranking.rank("streaming", last: start.addingTimeInterval(0.9), bytes: 2_000)
        _ = ranking.rank("other", last: start.addingTimeInterval(9.9), bytes: 700)
        ranking.end()
        ranking.begin(now: start.addingTimeInterval(11), live: true)
        let again = ranking.rank("streaming", last: start.addingTimeInterval(10.8), bytes: 3_000)
        let goingOn = ranking.rank("other", last: start.addingTimeInterval(10.9), bytes: 800)
        ranking.end()
        check("…and something that went quiet, then busy again, goes back to the top", again.precedes(goingOn) == true)

        ranking.begin(now: start.addingTimeInterval(12), live: false)
        let past = ranking.rank("streaming", last: start.addingTimeInterval(11.5), bytes: 1), earlier = ranking.rank("other", last: start, bytes: 9)
        check("…while the history shows, nothing is busy now: the most recently busy first", past.busySince == nil && past.precedes(earlier) == true)
    }

    private static func checkOrderInPanel(_ app: AppModel, _ panel: MapPanelController) async {
        let monitor = app.monitor
        let outline = panel.outlineView
        /// The rows the outline shows, top to bottom, and the rows the panel worked out, in order, the open ones' children
        /// after them: the same when the outline has caught up.
        func shown() -> [String] { (0..<outline.numberOfRows).compactMap { (outline.item(atRow: $0) as? MapPanelRow)?.id } }
        func worked() -> [String] {
            var ids: [String] = []
            func walk(_ row: MapPanelRow) {
                ids.append(row.id)
                if outline.isItemExpanded(row) { row.children.forEach(walk) }
            }
            panel.rows.forEach(walk)
            return ids
        }

        panel.options.order = .data
        check("By Amount of Data, the apps that sent and received the most first", await waitFor {
            panel.options.order == .data && zip(panel.rows, panel.rows.dropFirst()).allSatisfy { $0.sent + $0.received >= $1.sent + $1.received }
        })
        panel.options.order = .traffic
        // Whatever is busy now comes before what isn't (allowing a second either way for the time between a reload
        // and this check), and what isn't, the most recently busy first.
        check("By Traffic, the apps busy now first, then the rest, the most recently busy first", await waitFor {
            let now = Date()
            let busy = panel.rows.map { now.timeIntervalSince($0.lastActivity) < TrafficRanking.busyFor - 1 }
            let quiet = panel.rows.map { now.timeIntervalSince($0.lastActivity) > TrafficRanking.busyFor + 1 }
            let quietRows = panel.rows.enumerated().filter { quiet[$0.offset] }.map(\.element)
            return !busy.enumerated().contains { index, isBusy in isBusy && quiet[..<index].contains(true) }
                && zip(quietRows, quietRows.dropFirst()).allSatisfy { $0.lastActivity >= $1.lastActivity }
        }, panel.rows.map { "\(MapPanelText.name(of: $0, monitor: monitor)) \(Int(Date().timeIntervalSince($0.lastActivity)))s" }.joined(separator: ", "))

        // An app that's quiet (the sample keeps others busy), open: new traffic on a quiet host of it.
        func quiet(_ row: MapPanelRow) -> Bool { Date().timeIntervalSince(row.lastActivity) > TrafficRanking.busyFor + 1 }
        func ages() -> String {
            panel.rows.map { "\(MapPanelText.name(of: $0, monitor: monitor)) \(Int(Date().timeIntervalSince($0.lastActivity)))s" }.joined(separator: ", ")
        }
        // First with the pointer over the list, from before the app is picked (the sample's own traffic may make it busy
        // at any moment): nothing moves from under it, the open app's hosts included.
        panel.scrollView.pointerInsideForTest = true
        let quietApps = panel.rows.filter { $0.isApp && quiet($0) && panel.rows.first !== $0 }
        guard let appRow = quietApps.last(where: { $0.children.count > 1 }) ?? quietApps.last,
              let hostRow = appRow.children.last(where: quiet), let host = hostRow.host, let identity = monitor.identity(host.app) else {
            panel.scrollView.pointerInsideForTest = nil
            check("the sample has a quiet app to get busy, below the top of the list", false, ages())
            return
        }
        panel.expand(appRow)
        _ = await waitFor { shown() == worked() }
        let name = MapPanelText.name(of: appRow, monitor: monitor)
        let now = Date(), id = UUID()
        let named = IPAddress(host.name) == nil
        let facts = FlowFacts(id: id, started: now, direction: host.direction, transport: host.transports.first ?? .tcp,
                              remote: NetworkEndpoint(address: named ? host.addresses.first ?? "203.0.113.9" : host.name, port: host.ports.first ?? 443),
                              local: nil, remoteHostname: named ? host.name : nil, app: identity, via: nil, pid: 0)
        guard HostKey(facts).id == host.id else {
            panel.scrollView.pointerInsideForTest = nil
            check("a connection made for one of \(name)’s hosts is listed with it", false, "\(HostKey(facts).id) for \(host.id)")
            return
        }
        let shownBefore = shown()
        monitor.load([FlowRecord(facts: facts, traffic: FlowTraffic(id: id, received: 2_000, sent: 300, at: now), closed: nil,
                                 verdict: FlowVerdict(.allowed, .rule, rule: nil))])
        let reloaded = await waitFor { now.timeIntervalSince(appRow.lastActivity) < 1 }
        let shownHeld = shown()
        check("With the pointer over the list, an app that just got busy stays where it is, and so does every other row",
              reloaded && panel.rows.first !== appRow && shownHeld.filter(shownBefore.contains) == shownBefore.filter(shownHeld.contains)
                && shownHeld == worked(), "\(name): before \(shownBefore), held \(shownHeld)")
        // Then it leaves.
        panel.scrollView.pointerInsideForTest = nil
        panel.scrollView.onPointerExit?()
        check("…an app that just got busy goes to the top, the host it’s busy with first among its hosts", await waitFor {
            panel.rows.first === appRow && appRow.children.first === hostRow
        }, "\(name): \(ages())")
        check("…the rows on screen moved to the same places, the app still open", await waitFor {
            outline.row(forItem: appRow) == 0 && outline.isItemExpanded(appRow) && shown() == worked()
        }, "\(outline.row(forItem: appRow))")
        panel.expand(appRow, false)
        // The connection closes, as the filter would say.
        monitor.apply([.closed(FlowTraffic(id: id, received: 2_000, sent: 300, at: now))])
    }
}
#endif
