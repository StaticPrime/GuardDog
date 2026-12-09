import Foundation
import Testing
@testable import GuardDogKit

/// The Monitor's search, filter bar and groupings.
struct MonitorQueryTests {
    static let t0 = Date(timeIntervalSince1970: 1_000)

    /// Safari to two hosts of one domain and one of another, a printer on the local network, curl for Terminal, and
    /// an incoming ssh connection; with countries and networks as the location database would give them.
    static func hosts() -> (hosts: [HostSummary], identities: [String: ProcessIdentity]) {
        var ledger = TrafficLedger()
        let flows = [
            Fixtures.flow(host: "www.example.com", address: "203.0.113.5", started: t0),
            Fixtures.flow(host: "static.example.com", address: "203.0.113.6", started: t0 + 1),
            Fixtures.flow(host: "news.example.co.uk", address: "198.51.100.7", started: t0 + 2),
            Fixtures.flow(host: nil, address: "192.168.1.30", port: 631, started: t0 + 3),
            Fixtures.flow(app: Fixtures.terminal, via: Fixtures.curl, host: "api.example.com", address: "203.0.113.9", port: 8443, started: t0 + 4),
            Fixtures.flow(app: SampleTraffic.sshd, host: nil, address: "192.168.1.20", port: 22, direction: .incoming, started: t0 + 5),
        ]
        ledger.apply(flows.map { FilterEvent.opened($0, .watching) })
        ledger.apply(.verdict(flows[2].id, FlowVerdict(.denied, .rule, rule: UUID())))
        ledger.apply(.traffic(FlowTraffic(id: flows[0].id, received: 9_000, sent: 900, at: t0 + 10)))
        let geo: [String: GeoInfo] = ["203.0.113.5": GeoInfo(country: "FR", asn: 64500, organization: "Example Hosting SA"),
                                      "203.0.113.6": GeoInfo(country: "FR", asn: 64500, organization: "Example Hosting SA"),
                                      "203.0.113.9": GeoInfo(country: "FR", asn: 64500, organization: "Example Hosting SA"),
                                      "198.51.100.7": GeoInfo(country: "GB", asn: 64501, organization: "Example Media Ltd")]
        let hosts = ledger.hosts().map { host in
            var host = host
            host.geo = host.internetAddress.flatMap { geo[$0] }
            return host
        }
        return (hosts, ledger.identities)
    }

    static func names(_ identities: [String: ProcessIdentity]) -> (String) -> String {
        { identities[$0]?.displayName ?? $0 }
    }

    @Test("search terms: scopes, quotes, exclusions; every term must match")
    func parsing() {
        let query = SearchQuery(#"app:"Visual Studio" -host:example.com port:443 safari COUNTRY:fr nothing:here"#)
        #expect(query.terms == [SearchQuery.Term(scope: .app, value: "Visual Studio"),
                                SearchQuery.Term(scope: .host, value: "example.com", excluded: true),
                                SearchQuery.Term(scope: .port, value: "443"),
                                SearchQuery.Term(scope: .any, value: "safari"),
                                SearchQuery.Term(scope: .country, value: "fr"),
                                SearchQuery.Term(scope: .any, value: "nothing:here")])
        #expect(SearchQuery("  ").isEmpty && SearchQuery("app:").isEmpty)
    }

    @Test("each scope matches what it names", arguments: [
        ("app:terminal", ["api.example.com"]),
        ("app:curl", ["api.example.com"]),
        ("host:example.com", ["api.example.com", "static.example.com", "www.example.com"]),
        ("-host:example", ["192.168.1.20", "192.168.1.30"]),
        ("ip:192.168.1.0/24", ["192.168.1.20", "192.168.1.30"]),
        ("ip:203.0.113.9", ["api.example.com"]),
        ("port:631", ["192.168.1.30"]),
        ("port:8000-9000", ["api.example.com"]),
        ("country:gb", ["news.example.co.uk"]),
        ("country:france", ["api.example.com", "static.example.com", "www.example.com"]),
        ("org:media", ["news.example.co.uk"]),
        ("org:as64500", ["api.example.com", "static.example.com", "www.example.com"]),
        ("safari static", ["static.example.com"]),
        ("hosting", ["api.example.com", "static.example.com", "www.example.com"]),
    ])
    func scopes(_ text: String, _ expected: [String]) {
        let (hosts, identities) = Self.hosts()
        let found = MonitorFilter(search: SearchQuery(text)).apply(hosts, identities: identities).map(\.name).sorted()
        #expect(found == expected)
    }

    @Test("the filter bar: direction, verdict, local network and other people's connections")
    func filterBar() {
        let (hosts, identities) = Self.hosts()
        func names(_ filter: MonitorFilter) -> [String] { filter.apply(hosts, identities: identities).map(\.name).sorted() }
        #expect(names(MonitorFilter(direction: .incoming)) == ["192.168.1.20"])
        #expect(names(MonitorFilter(verdict: .denied)) == ["news.example.co.uk"])
        #expect(names(MonitorFilter(showLocalNetwork: false)).contains("192.168.1.30") == false)
        #expect(names(MonitorFilter(showLocalNetwork: false)).contains("192.168.1.20"), "incoming connections aren't the local network's")
        let denied = hosts.first { $0.name == "news.example.co.uk" }!.verdicts.ruleIDs[0]
        #expect(MonitorFilter(verdict: .toReview).apply(hosts, identities: identities) { $0 == denied }.map(\.name) == ["news.example.co.uk"])
        // Hosts whose users aren't known are always shown.
        var shared = hosts
        shared[0].userIDs = [502]
        shared[1].userIDs = [501, 502]
        let mine = MonitorFilter(showOtherUsers: false, currentUser: 501).apply(shared, identities: identities)
        #expect(mine.count == hosts.count - 1 && !mine.contains { $0.id == shared[0].id })
    }

    @Test("by app: domains with one host show as that host; incoming and local network apart, after the rest")
    func byApp() throws {
        let (hosts, identities) = Self.hosts()
        let tree = TrafficTree.build(hosts, grouping: .app, order: .name, names: Self.names(identities))
        #expect(tree.map(\.id) == ["a:" + Fixtures.safari.key, "a:" + SampleTraffic.sshd.key, "a:" + Fixtures.terminal.key])
        let safari = tree[0]
        #expect(safari.hostCount == 4 && safari.totalConnections == 4 && safari.received == 9_000)
        #expect(safari.children.map(\.kind) == [.domain("example.com"), .host(hosts.first { $0.name == "news.example.co.uk" }!),
                                                .group(.localNetwork)])
        #expect(safari.children[0].children.map(\.host?.name) == ["static.example.com", "www.example.com"])
        #expect(safari.children[0].scope == TrafficScope(app: Fixtures.safari.key, domain: "example.com"))
        #expect(safari.children[0].country == "FR" && safari.country == nil)
        #expect(tree[1].children.map(\.kind) == [.group(.incoming)])
        // Ids stay unique across the tree.
        let ids = tree.flatMap { $0.flattened() }.map(\.id)
        #expect(Set(ids).count == ids.count)
    }

    @Test("by domain and by country")
    func otherGroupings() throws {
        let (hosts, identities) = Self.hosts()
        let byDomain = TrafficTree.build(hosts, grouping: .domain, order: .name, names: Self.names(identities))
        let example = try #require(byDomain.first { $0.kind == .domain("example.com") })
        #expect(example.children.count == 2 && example.hostCount == 3)
        #expect(example.children.first?.scope == TrafficScope(app: Fixtures.safari.key, domain: "example.com"))
        let byCountry = TrafficTree.build(hosts, grouping: .country, order: .traffic, names: Self.names(identities))
        #expect(byCountry.first?.kind == .country("FR"))
        #expect(byCountry.map(\.id).last == "c:", "hosts with no location go last when names are equal… or by traffic")
        let france = byCountry[0]
        #expect(france.children.count == 2 && france.scope == TrafficScope(country: "FR"))
        let ids = byCountry.flatMap { $0.flattened() }.map(\.id)
        #expect(Set(ids).count == ids.count)
    }

    @Test("a scope picks its hosts, and says the same to the history")
    func scopeContains() {
        let (hosts, _) = Self.hosts()
        let scope = TrafficScope(app: Fixtures.safari.key, domain: "example.com")
        #expect(hosts.filter(scope.contains).map(\.name).sorted() == ["static.example.com", "www.example.com"])
        #expect(scope.historyScope(hosts).hosts.count == 2 && scope.historyScope(hosts).apps.isEmpty)
        #expect(TrafficScope.app(Fixtures.terminal.key).historyScope(hosts) == HistoryScope(apps: [Fixtures.terminal.key]))
        #expect(hosts.filter(TrafficScope.country("").contains).count == 2)
        #expect(hosts.filter(TrafficScope(group: .localNetwork).contains).map(\.name) == ["192.168.1.30"])
    }

    @Test("several rows chosen: the apps chosen whole, and the other rows' hosts; catches a host counted twice with its app")
    func severalScopes() {
        let (hosts, _) = Self.hosts()
        let terminal = TrafficScope.app(Fixtures.terminal.key)
        let examples = TrafficScope(app: Fixtures.safari.key, domain: "example.com")
        let both = [terminal, examples].historyScope(hosts)
        #expect(both.apps == [Fixtures.terminal.key])
        #expect(both.hosts.map(\.name).sorted() == ["static.example.com", "www.example.com"])
        // A host of Terminal's, chosen with Terminal itself, is already in it.
        let api = hosts.first { $0.name == "api.example.com" }!
        let withHost = [terminal, .host(app: Fixtures.terminal.key, host: api.id)].historyScope(hosts)
        #expect(withHost == HistoryScope(apps: [Fixtures.terminal.key]))
        // One scope says what it says alone; none says nothing.
        #expect([examples].historyScope(hosts) == examples.historyScope(hosts))
        #expect([TrafficScope]().historyScope(hosts).isEverything)
        // The hosts in any of them, each once.
        let covered = hosts.filter { host in [terminal, examples, .host(app: Fixtures.terminal.key, host: api.id)].contains { $0.contains(host) } }
        #expect(covered.map(\.name).sorted() == ["api.example.com", "static.example.com", "www.example.com"])
    }

    @Test("a host from the history reads like a live one")
    func fromHistory() {
        let key = HostKey(app: Fixtures.safari.key, direction: .outgoing, name: "www.example.com")
        let host = HostSummary(HistoryHost(key: key, app: Fixtures.safari, addresses: ["203.0.113.5"], ports: [443], transports: [.tcp],
                                           viaNames: [], counts: HistoryCounts(sent: 1, received: 2, connections: 5, denied: 2),
                                           ruleIDs: [], firstSeen: Self.t0, lastActivity: Self.t0 + 1))
        #expect(host.id == key.id && host.domain == "example.com" && host.scope == .internet)
        #expect(host.verdicts.allowed == 3 && host.verdicts.denied == 2 && host.openConnections == 0)
    }

    @Test("city: matches a host's town or city, or its region: catches places left out of the search")
    func cityScope() {
        let (hosts, identities) = Self.hosts()
        let places = ["203.0.113.5": GeoPlace(city: "Paris", region: "Île-de-France", latitude: 48.8566, longitude: 2.3522),
                      "198.51.100.7": GeoPlace(city: "London", region: "England", latitude: 51.5074, longitude: -0.1278)]
        let placed = hosts.map { host in
            var host = host
            if let address = host.internetAddress { host.geo?.place = places[address] }
            return host
        }
        func found(_ text: String) -> [String] {
            MonitorFilter(search: SearchQuery(text)).apply(placed, identities: identities).map(\.name).sorted()
        }
        #expect(found("city:london") == ["news.example.co.uk"])
        #expect(found("city:england") == ["news.example.co.uk"], "its region")
        #expect(found(#"city:"Île-de""#) == ["www.example.com"])
        #expect(found("city:berlin").isEmpty)
        #expect(found("paris") == ["www.example.com"], "a word without a scope looks at places too")
        #expect(!found("-city:paris").contains("www.example.com"))
    }
}
