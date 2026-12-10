import Foundation
import Testing
@testable import GuardDogKit

/// macOS's own background programs, which the Monitor's lists put together under macOS, and the apps that come with
/// macOS, which stay apps of their own.
struct MacOSServiceTests {
    private static func apple(_ path: String, _ signingID: String? = nil) -> ProcessIdentity {
        ProcessIdentity(signingID: signingID ?? (path as NSString).lastPathComponent, teamID: nil, signer: .apple, path: path, cdhash: "01")
    }

    @Test("macOS's background programs are services: in /usr/libexec, in CoreServices, in a framework, an app extension")
    func services() {
        #expect(Self.apple("/usr/libexec/timed", "com.apple.timed").isMacOSService)
        #expect(Self.apple("/usr/libexec/apsd", "com.apple.apsd").isMacOSService)
        #expect(Self.apple("/System/Library/CoreServices/ControlCenter.app/Contents/MacOS/ControlCenter", "com.apple.controlcenter").isMacOSService,
                "Control Center is an app, but one macOS runs itself")
        #expect(SampleTraffic.mDNSResponder.isMacOSService)
        #expect(SampleTraffic.softwareUpdate.isMacOSService)
        #expect(SampleTraffic.sshd.isMacOSService)
        #expect(SampleTraffic.vpnTunnel.isMacOSService, "an app extension of macOS's own")
    }

    @Test("the apps that come with macOS stay apps: Music, Safari in its cryptex, Terminal in Utilities, Mail")
    func appsThatComeWithMacOS() {
        #expect(!Self.apple("/System/Applications/Music.app/Contents/MacOS/Music", "com.apple.Music").isMacOSService)
        let safari = Self.apple("/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app/Contents/MacOS/Safari", "com.apple.Safari")
        #expect(safari.isMacOSComponent, "Safari's cryptex is on a system volume")
        #expect(!safari.isMacOSService, "Safari is an app people open")
        #expect(!Self.apple("/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal", "com.apple.Terminal").isMacOSService)
        #expect(!SampleTraffic.mail.isMacOSService)
        #expect(!SampleTraffic.terminal.isMacOSService)
        #expect(!SampleTraffic.safari.isMacOSService)
    }

    @Test("other programs aren't macOS's: Xcode in Applications, a Developer ID app, an unsigned tool, the Simulator's, an unknown one")
    func notMacOS() {
        #expect(!Self.apple("/Applications/Xcode.app/Contents/MacOS/Xcode", "com.apple.dt.Xcode").isMacOSService, "Apple's, but not part of macOS")
        #expect(!SampleTraffic.guardDog.isMacOSService)
        let developerID = ProcessIdentity(signingID: "com.example.app", teamID: "ABCDE12345", signer: .developerID,
                                          path: "/System/Library/CoreServices/Example.app/Contents/MacOS/Example", cdhash: "aa")
        #expect(!developerID.isMacOSService, "only Apple's signature makes it macOS's, wherever it is")
        let unsigned = ProcessIdentity(signingID: nil, teamID: nil, signer: .unsigned, path: "/usr/local/bin/tool", cdhash: nil)
        #expect(!unsigned.isMacOSService)
        let unsignedInLibexec = ProcessIdentity(signingID: nil, teamID: nil, signer: .unsigned, path: "/usr/libexec/tool", cdhash: nil)
        #expect(!unsignedInLibexec.isMacOSService, "an unsigned program in a system folder isn't macOS's")
        #expect(!SampleTraffic.syncTool.isMacOSService)
        let simulator = Self.apple(
            "/Library/Developer/CoreSimulator/Volumes/iOS_22A3351/Library/Developer/CoreSimulator/Profiles/Runtimes/iOS 18.0.simruntime/Contents/Resources/RuntimeRoot/usr/libexec/timed",
            "com.apple.timed")
        #expect(simulator.isSimulator)
        #expect(!simulator.isMacOSService, "a simulated device's programs are the Simulator's, not the Mac's")
        let simulatorSystem = Self.apple("/System/Library/Developer/CoreSimulator/Devices/ABC/data/usr/libexec/apsd", "com.apple.apsd")
        #expect(!simulatorSystem.isMacOSService)
        #expect(!ProcessIdentity.unknown.isMacOSService)
    }

    @Test("by app, macOS's programs are listed under one macOS row that sums them up and sorts among the apps as macOS")
    func macOSRow() throws {
        let t0 = Date(timeIntervalSince1970: 1_000)
        var ledger = TrafficLedger()
        let flows = [
            Fixtures.flow(host: "www.example.com", address: "203.0.113.5", started: t0),
            Fixtures.flow(app: Fixtures.terminal, via: Fixtures.curl, host: "api.example.com", address: "203.0.113.9", started: t0 + 1),
            Fixtures.flow(app: SampleTraffic.sshd, host: nil, address: "192.168.1.20", port: 22, direction: .incoming, started: t0 + 2),
            Fixtures.flow(app: SampleTraffic.softwareUpdate, host: "swscan.apple.com", address: "203.0.113.50", started: t0 + 3),
            Fixtures.flow(app: SampleTraffic.softwareUpdate, host: "swdist.apple.com", address: "203.0.113.51", started: t0 + 4),
        ]
        ledger.apply(flows.map { FilterEvent.opened($0, .watching) })
        ledger.apply(.verdict(flows[3].id, FlowVerdict(.denied, .rule, rule: UUID())))
        ledger.apply(.traffic(FlowTraffic(id: flows[2].id, received: 4_000, sent: 1_000, at: t0 + 10)))
        ledger.apply(.traffic(FlowTraffic(id: flows[4].id, received: 90_000, sent: 2_000, at: t0 + 10)))
        let hosts = ledger.hosts()
        let identities = ledger.identities
        let services = Set(identities.filter { $0.value.isMacOSService }.keys)
        #expect(services == [SampleTraffic.sshd.key, SampleTraffic.softwareUpdate.key])
        let names: (String) -> String = { identities[$0]?.displayName ?? $0 }

        let tree = TrafficTree.build(hosts, grouping: .app, order: .name, macOS: services, names: names)
        #expect(tree.map(\.id) == [TrafficTree.macOSID, "a:" + Fixtures.safari.key, "a:" + Fixtures.terminal.key], "macOS, Safari, Terminal")
        let macOS = try #require(tree.first { $0.isMacOS })
        #expect(macOS.kind == .macOS && macOS.id == TrafficTree.macOSID)
        #expect(macOS.children.map(\.id) == ["a:" + SampleTraffic.softwareUpdate.key, "a:" + SampleTraffic.sshd.key], "its programs, by name")
        #expect(macOS.hostCount == 3 && macOS.totalConnections == 3 && macOS.received == 94_000 && macOS.sent == 3_000)
        #expect(macOS.verdicts.denied == 1)
        #expect(macOS.scopes == [.app(SampleTraffic.softwareUpdate.key), .app(SampleTraffic.sshd.key)], "choosing it chooses its programs")
        #expect(macOS.children[0].children.count == 1 && macOS.children[0].children[0].kind == .domain("apple.com"), "each opens as an app does")
        #expect(tree[1].scopes == [tree[1].scope])

        let byTraffic = TrafficTree.build(hosts, grouping: .app, order: .traffic, macOS: services, names: names)
        #expect(byTraffic.first?.isMacOS == true, "by traffic, by its programs' together")
        let ids = tree.flatMap { $0.flattened() }.map(\.id)
        #expect(Set(ids).count == ids.count)

        // None listed: no row; other groupings, and no services given, as they were.
        let noServices = TrafficTree.build(hosts.filter { !services.contains($0.app) }, grouping: .app, order: .name, macOS: services, names: names)
        #expect(!noServices.contains { $0.isMacOS } && noServices.count == 2)
        #expect(TrafficTree.build(hosts, grouping: .app, order: .name, names: names).count == 4)
        let byDomain = TrafficTree.build(hosts, grouping: .domain, order: .name, macOS: services, names: names)
        #expect(!byDomain.flatMap { $0.flattened() }.contains { $0.isMacOS })
        let byCountry = TrafficTree.build(hosts, grouping: .country, order: .name, macOS: services, names: names)
        #expect(!byCountry.flatMap { $0.flattened() }.contains { $0.isMacOS })
    }
}
