import Foundation
import Testing
@testable import GuardDogKit

/// The Monitor's tally: connections as they open, carry traffic and close, summed up by app and host.
struct TrafficLedgerTests {
    let t0 = Date(timeIntervalSince1970: 1_000)

    @Test("a connection opens, carries traffic and closes")
    func lifecycle() throws {
        var ledger = TrafficLedger()
        let flow = Fixtures.flow(host: "example.com", address: "192.0.2.1", started: t0)
        ledger.apply(.opened(flow, .watching))
        ledger.apply(.traffic(FlowTraffic(id: flow.id, received: 1_000, sent: 100, at: t0 + 1)))
        ledger.apply(.closed(FlowTraffic(id: flow.id, received: 5_000, sent: 300, at: t0 + 2)))
        let live = try #require(ledger.flows[flow.id])
        #expect(live.received == 5_000 && live.sent == 300)
        #expect(live.closed == t0 + 2 && !live.isOpen)
        #expect(live.lastActivity == t0 + 2)
    }

    @Test("a report that arrives late never takes traffic away")
    func lateReports() {
        var ledger = TrafficLedger()
        let flow = Fixtures.flow(host: "example.com", address: "192.0.2.1", started: t0)
        ledger.apply([.opened(flow, .watching), .traffic(FlowTraffic(id: flow.id, received: 9_000, sent: 900, at: t0 + 5)),
                      .traffic(FlowTraffic(id: flow.id, received: 4_000, sent: 400, at: t0 + 3))])
        #expect(ledger.flows[flow.id]?.received == 9_000)
        #expect(ledger.flows[flow.id]?.lastActivity == t0 + 5)
    }

    @Test("traffic for a connection it never saw open is left out")
    func unknownTraffic() {
        var ledger = TrafficLedger()
        ledger.apply(.traffic(FlowTraffic(id: UUID(), received: 1, sent: 1, at: t0)))
        ledger.apply(.closed(FlowTraffic(id: UUID(), received: 1, sent: 1, at: t0)))
        #expect(ledger.flows.isEmpty)
    }

    @Test("apps hold their hosts; each host sums its connections, addresses, ports and helpers")
    func summaries() throws {
        var ledger = TrafficLedger()
        let a = Fixtures.flow(via: SampleTraffic.webKitNetworking, host: "example.com", address: "192.0.2.1", started: t0)
        let b = Fixtures.flow(via: SampleTraffic.webKitNetworking, host: "example.com", address: "192.0.2.2", port: 80, started: t0 + 1)
        let c = Fixtures.flow(host: "example.org", address: "198.51.100.1", started: t0 + 2)
        let d = Fixtures.flow(app: Fixtures.terminal, via: Fixtures.curl, host: nil, address: "203.0.113.9", started: t0 + 3)
        let incoming = Fixtures.flow(app: SampleTraffic.sshd, host: nil, address: "192.168.1.20", port: 50_123, direction: .incoming, started: t0)
        ledger.apply([a, b, c, d, incoming].map { FilterEvent.opened($0, .watching) })
        ledger.apply(.traffic(FlowTraffic(id: a.id, received: 100, sent: 10, at: t0 + 4)))
        ledger.apply(.closed(FlowTraffic(id: b.id, received: 50, sent: 5, at: t0 + 5)))

        let apps = ledger.summaries()
        #expect(apps.map(\.identity.displayName) == ["Safari", "sshd-session", "Terminal"])
        let safari = try #require(apps.first { $0.identity == Fixtures.safari })
        #expect(safari.totalConnections == 3 && safari.openConnections == 2)
        #expect(safari.received == 150 && safari.sent == 15)
        #expect(safari.hosts.map(\.name) == ["example.com", "example.org"])
        let host = safari.hosts[0]
        #expect(host.addresses == ["192.0.2.1", "192.0.2.2"])
        #expect(host.ports == [80, 443])
        #expect(host.viaNames == ["WebKit Networking"])
        #expect(host.totalConnections == 2 && host.openConnections == 1)
        #expect(host.scope == .internet)
        let terminal = try #require(apps.first { $0.identity == Fixtures.terminal })
        #expect(terminal.hosts.first?.name == "203.0.113.9", "no name: listed by address")
        let ssh = try #require(apps.first { $0.identity == SampleTraffic.sshd })
        #expect(ssh.hosts.first?.direction == .incoming && ssh.hosts.first?.scope == .localNetwork)
        let totals = ledger.totals
        #expect(totals.received == 150 && totals.sent == 15 && totals.open == 4)
    }

    @Test("the same host reached both ways is two rows")
    func directionsApart() {
        var ledger = TrafficLedger()
        ledger.apply(.opened(Fixtures.flow(host: nil, address: "192.168.1.20"), .watching))
        ledger.apply(.opened(Fixtures.flow(host: nil, address: "192.168.1.20", direction: .incoming), .watching))
        #expect(ledger.summaries().first?.hosts.count == 2)
    }

    @Test("searching keeps an app that matches whole, and only the matching hosts of the others")
    func search() throws {
        var ledger = TrafficLedger()
        ledger.apply([Fixtures.flow(host: "example.com", address: "192.0.2.1"), Fixtures.flow(host: "example.org", address: "192.0.2.2"),
                      Fixtures.flow(app: Fixtures.terminal, via: Fixtures.curl, host: "example.org", address: "192.0.2.2")].map { FilterEvent.opened($0, .watching) })
        let bySafari = ledger.summaries(matching: "SAFARI")
        #expect(bySafari.count == 1 && bySafari[0].hosts.count == 2)
        let byHost = ledger.summaries(matching: "example.org")
        #expect(byHost.count == 2)
        #expect(byHost.allSatisfy { $0.hosts.map(\.name) == ["example.org"] })
        #expect(try #require(byHost.first { $0.identity == Fixtures.safari }).totalConnections == 1)
        #expect(ledger.summaries(matching: "192.0.2.1").first?.hosts.map(\.name) == ["example.com"])
        #expect(ledger.summaries(matching: "nothing like it").isEmpty)
    }

    @Test("orders apps by name, traffic, connections or last activity")
    func ordering() {
        var ledger = TrafficLedger()
        let quiet = Fixtures.flow(app: Fixtures.terminal, host: "a.example", address: "192.0.2.1", started: t0 + 50)
        let busy = Fixtures.flow(host: "b.example", address: "192.0.2.2", started: t0)
        ledger.apply([.opened(quiet, .watching), .opened(busy, .watching), .traffic(FlowTraffic(id: busy.id, received: 10_000, sent: 0, at: t0 + 10))])
        #expect(ledger.summaries(order: .name).map(\.identity.displayName) == ["Safari", "Terminal"])
        #expect(ledger.summaries(order: .traffic).first?.identity.displayName == "Safari")
        #expect(ledger.summaries(order: .lastActivity).first?.identity.displayName == "Terminal")
    }

    @Test("closed connections go after a while; open ones stay")
    func prune() {
        var ledger = TrafficLedger(keepClosedFor: 60, capacity: 100)
        let old = Fixtures.flow(host: "old.example", address: "192.0.2.1", started: t0)
        let open = Fixtures.flow(host: "open.example", address: "192.0.2.2", started: t0)
        ledger.apply([.opened(old, .watching), .opened(open, .watching), .closed(FlowTraffic(id: old.id, received: 1, sent: 1, at: t0 + 1))])
        ledger.prune(now: t0 + 30)
        #expect(ledger.flows.count == 2)
        ledger.prune(now: t0 + 120)
        #expect(ledger.flows.keys.sorted { $0.uuidString < $1.uuidString } == [open.id])
    }

    @Test("beyond its capacity, the connections closed longest ago go first")
    func capacity() {
        var ledger = TrafficLedger(keepClosedFor: 3_600, capacity: 3)
        let flows = (0..<5).map { Fixtures.flow(host: "h\($0).example", address: "192.0.2.\($0 + 1)", started: t0) }
        ledger.apply(flows.map { FilterEvent.opened($0, .watching) })
        for (index, flow) in flows.enumerated().prefix(3) {
            ledger.apply(.closed(FlowTraffic(id: flow.id, received: 0, sent: 0, at: t0 + Double(index))))
        }
        ledger.prune(now: t0 + 10)
        #expect(ledger.flows.count == 3)
        #expect(ledger.flows[flows[0].id] == nil && ledger.flows[flows[1].id] == nil)
        #expect(ledger.flows[flows[2].id] != nil && ledger.flows[flows[4].id] != nil)
    }

    @Test("a snapshot fills it, open and closed connections alike")
    func snapshot() {
        var ledger = TrafficLedger()
        let flow = Fixtures.flow(host: "example.com", address: "192.0.2.1", started: t0)
        ledger.load([FlowRecord(facts: flow, traffic: FlowTraffic(id: flow.id, received: 7, sent: 3, at: t0 + 9), closed: t0 + 9)])
        #expect(ledger.flows[flow.id]?.received == 7)
        #expect(ledger.flows[flow.id]?.isOpen == false)
    }
}

/// The made-up traffic GuardDog shows without its filter.
struct SampleTrafficTests {
    @Test("the same seed makes the same traffic")
    func deterministic() {
        let now = Date(timeIntervalSince1970: 2_000_000)
        var a = SampleTraffic(seed: 42), b = SampleTraffic(seed: 42)
        #expect(a.start(now: now).map(\.facts.id) == b.start(now: now).map(\.facts.id))
        #expect(a.tick(now: now + 1) == b.tick(now: now + 1))
    }

    @Test("it starts full and keeps changing, and the ledger can follow it")
    func feedsTheLedger() {
        let now = Date(timeIntervalSince1970: 2_000_000)
        var sample = SampleTraffic()
        var ledger = TrafficLedger()
        ledger.load(sample.start(now: now))
        let apps = ledger.summaries()
        #expect(apps.count == Set(SampleTraffic.patterns.map(\.app.key)).count)
        #expect(ledger.totals.open > 0)
        let before = ledger.totals
        for second in 1...30 { ledger.apply(sample.tick(now: now + Double(second))) }
        #expect(ledger.totals.received > before.received)
        #expect(ledger.flows.values.contains { $0.closed != nil })
        #expect(apps.contains { $0.hosts.contains { $0.direction == .incoming } })
        #expect(apps.contains { $0.hosts.contains { !$0.viaNames.isEmpty } })
    }

    @Test("names only example names, macOS's own and PuggleSoft's")
    func names() {
        for pattern in SampleTraffic.patterns {
            let host = pattern.host ?? ""
            #expect(host.isEmpty || host.hasSuffix("example.com") || host.hasSuffix("example.org") || host.hasSuffix("example.net")
                    || host.hasSuffix("apple.com") || host == "github.com" || host.hasSuffix("pugglesoft.com"), "\(host)")
            #expect(!host.contains(CatalogTests.unwanted))
        }
    }
}
