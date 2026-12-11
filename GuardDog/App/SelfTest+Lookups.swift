#if DEBUG
import AppKit
import GuardDogKit

/// The DNS lookups macOS makes for an app (mDNSResponder's, which the filter always allows) are listed with the host
/// they're for. A host is judged by the app's own connections to it: a lookup made after a long-lived connection opened
/// mustn't show the whole host as always allowed, whatever its rules say.
extension SelfTest {
    static func checkLookups(_ app: AppModel, _ controller: MainWindowController) async {
        let monitor = app.monitor
        let kept = (layout: app.settings.monitorLayout, sidebar: monitor.sidebar, search: monitor.search, grouping: monitor.grouping)
        monitor.sidebar = .allConnections
        monitor.search = ""
        monitor.grouping = .app
        monitor.mapPlaces = []
        monitor.selections = []

        let now = Date(), name = "connected.lookups.example.net", onlyName = "looked-up.lookups.example.net"
        // Safari's connection, open a minute, and a lookup macOS made for its name since; another name only looked up.
        let connection = FlowFacts(id: UUID(), started: now.addingTimeInterval(-60), direction: .outgoing, transport: .tcp,
                                   remote: NetworkEndpoint(address: "203.0.113.40", port: 443), local: nil, remoteHostname: name,
                                   app: SampleTraffic.safari, via: nil, pid: 0)
        func lookup(_ name: String) -> FlowFacts {
            FlowFacts(id: UUID(), started: now, direction: .outgoing, transport: .udp, remote: NetworkEndpoint(address: "192.168.1.1", port: 53),
                      local: nil, remoteHostname: name, app: SampleTraffic.safari, via: SampleTraffic.mDNSResponder, pid: 0)
        }
        let later = lookup(name), only = lookup(onlyName)
        let allowed = FlowVerdict(.allowed, .exempt, rule: nil)
        monitor.load([
            FlowRecord(facts: connection, traffic: FlowTraffic(id: connection.id, received: 40_000, sent: 3_000, at: now), closed: nil,
                       verdict: FlowVerdict(.allowed, .rule, rule: nil)),
            FlowRecord(facts: later, traffic: FlowTraffic(id: later.id, received: 120, sent: 40, at: now), closed: now, verdict: allowed),
            FlowRecord(facts: only, traffic: FlowTraffic(id: only.id, received: 120, sent: 40, at: now), closed: now, verdict: allowed),
        ])
        let id = HostKey(connection).id, onlyID = HostKey(only).id
        check("a DNS lookup macOS made for Safari is listed with the host it’s for", await waitFor {
            monitor.host(id).map { $0.ports.contains(443) && $0.ports.contains(53) } == true && monitor.host(onlyID) != nil
        }, monitor.host(id).map { "ports \($0.ports)" } ?? "not listed")

        if let host = monitor.host(id), let onlyHost = monitor.host(onlyID) {
            let judged = monitor.facts(for: host)
            check("…and the host is judged by Safari’s own connection, not the lookup made since",
                  judged?.id == connection.id, judged.map { "\($0.servicePort ?? 0) via \($0.via?.displayName ?? "none")" } ?? "none")
            check("…one only looked up so far by its lookup, which the filter always allows",
                  monitor.facts(for: onlyHost).map(FilterCore.isResolverLookup) == true)
            let madeUp = monitor.judged(host, own: nil, lookup: later)
            check("…and, with its connection gone from the list, by one made up on the port it used, not the lookup’s",
                  madeUp.map { !FilterCore.isResolverLookup($0) && $0.servicePort == 443 } == true, madeUp.map { "port \($0.servicePort ?? 0)" } ?? "none")

            // The Map view's panel's controls: worked out a few hosts at a time, and all at once (one pass over the
            // live connections).
            let few = RuleStandings().states(for: [host, onlyHost], monitor: monitor, state: app.state)
            check("…its control in the Map view’s panel isn’t “Always allowed”, while the host only looked up has the lock",
                  few[id] != .exempt && few[onlyID] == .exempt, "\(few[id]?.title ?? "none"), \(few[onlyID]?.title ?? "none")")
            let hosts = monitor.hosts
            let many = RuleStandings().states(for: hosts, monitor: monitor, state: app.state)
            check("…and the same when many hosts are worked out at once", hosts.count > 8 && many[id] != .exempt && many[onlyID] == .exempt,
                  "\(hosts.count) hosts: \(many[id]?.title ?? "none"), \(many[onlyID]?.title ?? "none")")

            controller.showMapLayout(nil)
            func row(_ id: String) -> MapPanelRow? {
                func find(_ rows: [MapPanelRow]) -> MapPanelRow? {
                    for row in rows {
                        if row.id == id || row.host?.id == id { return row }
                        if let found = find(row.children) { return found }
                    }
                    return nil
                }
                return mapPanel(controller).flatMap { find($0.rows) }
            }
            check("…as the panel shows them", await waitFor(5) {
                row(id).map { $0.toggle != .exempt } == true && row(onlyID)?.toggle == .exempt
            }, "\(row(id)?.toggle.title ?? "not listed"), \(row(onlyID)?.toggle.title ?? "not listed")")
        }

        monitor.forget(HistoryScope(hosts: [HostKey(connection), HostKey(only)]))
        monitor.selections = []
        monitor.sidebar = kept.sidebar
        monitor.search = kept.search
        monitor.grouping = kept.grouping
        app.settings.monitorLayout = kept.layout
    }
}
#endif
