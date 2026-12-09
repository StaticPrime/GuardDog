import Foundation
import Testing
@testable import GuardDogKit

/// The Monitor's continents, its order by denials, "From Now", the sound and notification filter, telling extensions
/// apart, the Code ID, and which rules Reset lets go of.
struct MonitorParityTests {
    static let t0 = Date(timeIntervalSince1970: 1_000)

    // MARK: Continents

    /// Where the table departs from the Unicode region data on purpose (see `Continent.countries`).
    static let departures: [String: Continent] = ["AQ": .antarctica, "BV": .antarctica, "GS": .antarctica, "HM": .antarctica,
                                                  "TF": .antarctica, "CY": .europe, "AC": .africa, "TA": .africa, "DG": .africa,
                                                  "CP": .northAmerica]

    @Test("every country macOS knows has the continent its region data gives it: catches a code filed on the wrong continent or left out")
    func continentsFollowTheRegionData() {
        var checked = 0
        for region in Locale.Region.isoRegions where region.identifier.count == 2 {
            guard let continent = region.continent?.identifier, region.identifier != "QO" else { continue }
            let expected: Continent? = switch continent {
            case "002": .africa
            case "009": .oceania
            case "142": .asia
            case "150": .europe
            case "019": region.containingRegion?.identifier == "005" ? .southAmerica : .northAmerica
            default: nil
            }
            let wanted = Self.departures[region.identifier] ?? expected
            #expect(Continent.of(region.identifier) == wanted, "\(region.identifier)")
            checked += 1
        }
        #expect(checked > 240)
        #expect(Continent.countries.count == checked)
    }

    @Test("continents of a few places, by any case; codes that aren't one place have none: catches a lookup that only takes upper case")
    func continents() {
        #expect(Continent.of("fr") == .europe)
        #expect(Continent.of("US") == .northAmerica)
        #expect(Continent.of("br") == .southAmerica)
        #expect(Continent.of("JP") == .asia)
        #expect(Continent.of("ng") == .africa)
        #expect(Continent.of("NZ") == .oceania)
        #expect(Continent.of("AQ") == .antarctica)
        #expect(Continent.of("TR") == .asia && Continent.of("RU") == .europe)
        #expect(Continent.of("EU") == nil && Continent.of("UN") == nil && Continent.of("") == nil && Continent.of("XX") == nil)
        #expect(Continent.northAmerica.title == "North America")
    }

    // MARK: Order

    @Test("ordered by denials: the most denied first, then by name: catches denials sorted the wrong way, or not at all")
    func ordersByDenials() {
        var ledger = TrafficLedger()
        let flows = [
            Fixtures.flow(host: "a.example.com", address: "192.0.2.1", started: Self.t0),
            Fixtures.flow(host: "b.example.com", address: "192.0.2.2", started: Self.t0),
            Fixtures.flow(host: "b.example.com", address: "192.0.2.2", started: Self.t0 + 1),
            Fixtures.flow(host: "c.example.com", address: "192.0.2.3", started: Self.t0),
            Fixtures.flow(app: Fixtures.terminal, via: Fixtures.curl, host: "d.example.com", address: "192.0.2.4", started: Self.t0),
        ]
        ledger.apply(flows.map { FilterEvent.opened($0, .watching) })
        let deny = FlowVerdict(.denied, .rule, rule: UUID())
        for index in [1, 2, 4] { ledger.apply(.verdict(flows[index].id, deny)) }
        let apps = ledger.summaries(order: .denials)
        // Safari's three hosts: b twice denied, then a and c (none) by name. Terminal (one denial) after Safari (two).
        #expect(apps.map(\.identity.displayName) == ["Safari", "Terminal"])
        #expect(apps[0].hosts.map(\.name) == ["b.example.com", "a.example.com", "c.example.com"])
        let tree = TrafficTree.build(ledger.hosts(), grouping: .app, order: .denials) { ledger.identities[$0]?.displayName ?? $0 }
        #expect(tree.map(\.verdicts.denied) == [2, 1])
        #expect(TrafficOrder(rawValue: "denials") == .denials)
    }

    // MARK: From Now

    @Test("from a mark on: new connections whole, older ones only by their traffic since, idle ones left out: catches a mark that hides nothing or counts old bytes")
    func fromNow() {
        var ledger = TrafficLedger()
        let idle = Fixtures.flow(host: "idle.example.com", address: "192.0.2.1", started: Self.t0)
        let busy = Fixtures.flow(host: "busy.example.com", address: "192.0.2.2", started: Self.t0)
        ledger.apply([.opened(idle, .watching), .opened(busy, .watching)])
        ledger.apply(.traffic(FlowTraffic(id: idle.id, received: 5_000, sent: 500, at: Self.t0 + 5)))
        ledger.apply(.traffic(FlowTraffic(id: busy.id, received: 8_000, sent: 800, at: Self.t0 + 5)))
        let mark = ledger.mark(at: Self.t0 + 10)
        #expect(ledger.hosts(since: mark).isEmpty)
        #expect(ledger.totals(since: mark).received == 0)

        let fresh = Fixtures.flow(host: "new.example.com", address: "192.0.2.3", started: Self.t0 + 12)
        ledger.apply(.opened(fresh, .watching))
        ledger.apply(.traffic(FlowTraffic(id: fresh.id, received: 300, sent: 30, at: Self.t0 + 13)))
        ledger.apply(.traffic(FlowTraffic(id: busy.id, received: 9_000, sent: 850, at: Self.t0 + 14)))
        let since = Dictionary(uniqueKeysWithValues: ledger.hosts(since: mark).map { ($0.name, $0) })
        #expect(Set(since.keys) == ["busy.example.com", "new.example.com"])
        #expect(since["busy.example.com"]?.received == 1_000 && since["busy.example.com"]?.sent == 50)
        #expect(since["new.example.com"]?.received == 300)
        let totals = ledger.totals(since: mark)
        #expect(totals.received == 1_300 && totals.sent == 80 && totals.open == 2)
        // With no mark, everything as before.
        #expect(ledger.hosts(since: nil).count == 3)
        #expect(ledger.totals(since: nil).received == ledger.totals.received)
    }

    // MARK: The filter bar

    @Test("sound or notification: only hosts a telling rule covers pass: catches the choice letting everything through")
    func toldFilter() {
        let (hosts, identities) = MonitorQueryTests.hosts()
        let filter = MonitorFilter(verdict: .told)
        let passed = filter.apply(hosts, identities: identities, tells: { $0.name.hasPrefix("www.") })
        #expect(passed.map(\.name) == ["www.example.com"])
        #expect(filter.apply(hosts, identities: identities).isEmpty)
        #expect(VerdictFilter.told.title == "Sound or Notification")
        #expect(filter.isNarrowed)
    }

    @Test("network extensions' traffic can be left out: catches the switch hiding nothing, or other apps too")
    func networkExtensionsSwitch() {
        let (hosts, identities) = MonitorQueryTests.hosts()
        let terminal = Fixtures.terminal.key
        let shown = MonitorFilter(showNetworkExtensions: true, networkExtensions: [terminal]).apply(hosts, identities: identities)
        let hidden = MonitorFilter(showNetworkExtensions: false, networkExtensions: [terminal]).apply(hosts, identities: identities)
        #expect(shown.count == hosts.count)
        #expect(hidden.count == hosts.count - 1 && !hidden.contains { $0.app == terminal })
        #expect(MonitorFilter(showNetworkExtensions: false).isNarrowed && !MonitorFilter().isNarrowed)
    }

    // MARK: Extensions and Code IDs

    static func identity(_ path: String, signer: SignerKind = .developerID, team: String? = "ABCDE12345", id: String? = "com.example.vpn.tunnel") -> ProcessIdentity {
        ProcessIdentity(signingID: id, teamID: team, signer: signer, path: path, cdhash: "00")
    }

    @Test("app and system extensions are told by the innermost bundle: catches an app's helper, or an extension's helper, taken for an extension")
    func extensionKinds() {
        let appex = Self.identity("/Applications/Example VPN.app/Contents/PlugIns/Tunnel.appex/Contents/MacOS/Tunnel")
        #expect(appex.extensionKind == .appExtension)
        #expect(appex.extensionBundle?.path == "/Applications/Example VPN.app/Contents/PlugIns/Tunnel.appex")
        let system = Self.identity("/Library/SystemExtensions/1234/com.example.filter.systemextension/Contents/MacOS/com.example.filter")
        #expect(system.extensionKind == .systemExtension)
        #expect(Self.identity("/Applications/Example VPN.app/Contents/MacOS/Example VPN").extensionKind == nil)
        #expect(Self.identity("/Applications/Example.app/Contents/PlugIns/Share.appex/Contents/XPCServices/Helper.xpc/Contents/MacOS/Helper").extensionKind == nil)
        #expect(SampleTraffic.vpnTunnel.extensionKind == .appExtension)
        #expect(SampleTraffic.safari.extensionKind == nil && SampleTraffic.curl.extensionKind == nil)
        #expect(ExtensionKind.systemExtension.title == "System Extension")
    }

    @Test("network extensions are known by their Info.plist: catches a widget taken for a VPN, or a VPN missed")
    func networkExtensions() {
        let tunnel: [String: Any] = ["NSExtension": ["NSExtensionPointIdentifier": "com.apple.networkextension.packet-tunnel"]]
        let widget: [String: Any] = ["NSExtension": ["NSExtensionPointIdentifier": "com.apple.widgetkit-extension"]]
        let filter: [String: Any] = ["NetworkExtension": ["NEProviderClasses": ["com.apple.networkextension.filter-data": "Filter.Provider"]]]
        let endpoint: [String: Any] = ["NSEndpointSecurityEarlyBoot": false]
        #expect(NetworkExtensions.isProvider(info: tunnel) && NetworkExtensions.isProvider(info: filter))
        #expect(!NetworkExtensions.isProvider(info: widget) && !NetworkExtensions.isProvider(info: endpoint) && !NetworkExtensions.isProvider(info: [:]))

        let appex = Self.identity("/Applications/Example VPN.app/Contents/PlugIns/Tunnel.appex/Contents/MacOS/Tunnel")
        let system = Self.identity("/Library/SystemExtensions/1234/com.example.filter.systemextension/Contents/MacOS/com.example.filter")
        #expect(NetworkExtensions.isNetworkExtension(appex, info: tunnel))
        #expect(!NetworkExtensions.isNetworkExtension(appex, info: widget))
        #expect(!NetworkExtensions.isNetworkExtension(appex, info: nil))
        #expect(NetworkExtensions.isNetworkExtension(system, info: nil))
        #expect(!NetworkExtensions.isNetworkExtension(system, info: endpoint))
        // An app isn't one, whatever its Info.plist says.
        #expect(!NetworkExtensions.isNetworkExtension(SampleTraffic.safari, info: tunnel))
    }

    @Test("the Code ID: TEAM/identifier, APPLE/identifier, else the path: catches Apple's code shown with a team, or unsigned code with a made-up one")
    func codeIDs() {
        #expect(SampleTraffic.guardDog.codeID == "PNQZ3UU9R9/com.pugglesoft.GuardDog")
        #expect(SampleTraffic.safari.codeID == "APPLE/com.apple.Safari")
        #expect(SampleTraffic.syncTool.codeID == "/Users/Shared/bin/sync-tool")
        #expect(Self.identity("/Applications/Store.app/Contents/MacOS/Store", signer: .appStore, team: "STORE12345", id: "com.example.store").codeID
                == "STORE12345/com.example.store")
        #expect(Self.identity("/opt/tool", signer: .developerID, team: nil, id: "tool").codeID == "/opt/tool")
        #expect(Self.identity("/opt/tool", signer: .unsigned, team: nil, id: nil).codeID == "/opt/tool")
    }

    // MARK: Reset

    @Test("Reset lets go of the rules about nothing but a row's connections: catches it deleting a rule that reaches further, or missing one within")
    func rulesWithinARow() {
        let safari = ProcessMatch.program(ProgramMatch(identity: Fixtures.safari))
        let curl = ProcessMatch.program(ProgramMatch(identity: Fixtures.terminal, via: Fixtures.curl))
        let host = Rule(process: safari, direction: .outgoing, remote: .hosts(["www.example.com"]), action: .allow)
        let domain = Rule(process: safari, direction: .outgoing, remote: .domains(["example.com"]), action: .allow)
        let app = Rule(process: safari, direction: .both, action: .allow)

        // Rules for the host itself, its address, a port of it; through a helper too.
        #expect(Rule(process: safari, remote: .hosts(["WWW.example.com"]), action: .deny).isWithin(host))
        #expect(Rule(process: safari, remote: .hosts(["www.example.com"]), ports: .single(443), transport: .tcp, action: .allow).isWithin(host))
        #expect(Rule(process: safari, remote: .addresses(["192.0.2.10"]), action: .allow).isWithin(host, addresses: ["192.0.2.10"]))
        // Not: the whole domain, any server, both directions, another host, another app, another address.
        #expect(!domain.isWithin(host))
        #expect(!app.isWithin(host))
        #expect(!Rule(process: safari, direction: .both, remote: .hosts(["www.example.com"]), action: .allow).isWithin(host))
        #expect(!Rule(process: safari, remote: .hosts(["static.example.com"]), action: .allow).isWithin(host))
        #expect(!Rule(process: curl, remote: .hosts(["www.example.com"]), action: .allow).isWithin(host))
        #expect(!Rule(process: safari, remote: .addresses(["192.0.2.99"]), action: .allow).isWithin(host, addresses: ["192.0.2.10"]))
        #expect(!Rule(process: .any, remote: .hosts(["www.example.com"]), action: .allow).isWithin(host))

        // A domain's row takes in its hosts and subdomains; an app's row, everything about the app.
        #expect(host.isWithin(domain) && Rule(process: safari, remote: .domains(["cdn.example.com"]), action: .deny).isWithin(domain))
        #expect(!Rule(process: safari, remote: .domains(["example.org"]), action: .deny).isWithin(domain))
        #expect(host.isWithin(app) && domain.isWithin(app) && Rule(process: curl, action: .deny).isWithin(Rule(process: curl, direction: .both, action: .allow)))

        // The local network group, and incoming connections.
        let local = Rule(process: safari, direction: .outgoing, remote: .localNetwork, action: .allow)
        #expect(Rule(process: safari, remote: .addresses(["192.168.1.30"]), action: .allow).isWithin(local))
        #expect(!Rule(process: safari, remote: .addresses(["203.0.113.5"]), action: .allow).isWithin(local))
        let incoming = Rule(process: safari, direction: .incoming, action: .allow)
        #expect(Rule(process: safari, direction: .incoming, ports: .single(22), action: .allow).isWithin(incoming))
        #expect(!host.isWithin(incoming))
    }
}
