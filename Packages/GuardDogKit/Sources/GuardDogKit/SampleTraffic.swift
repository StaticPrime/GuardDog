import Foundation

/// Made-up connections from made-up but typical apps, for running GuardDog without its network filter: the self-tests,
/// screenshots and trying the interface out. The same seed always gives the same traffic. Names and addresses are the
/// ones set aside for examples (example.com, 192.0.2.0/24, 2001:db8::/32…), or macOS's own.
public struct SampleTraffic: Sendable {
    // MARK: The apps

    public static let safari = ProcessIdentity(signingID: "com.apple.Safari", teamID: nil, signer: .apple,
                                               path: "/Applications/Safari.app/Contents/MacOS/Safari", cdhash: "5afa21", bundleID: "com.apple.Safari")
    public static let webKitNetworking = ProcessIdentity(
        signingID: "com.apple.WebKit.Networking", teamID: nil, signer: .apple,
        path: "/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.Networking.xpc/Contents/MacOS/com.apple.WebKit.Networking",
        cdhash: "3e7b10", bundleID: "com.apple.WebKit.Networking")
    public static let mail = ProcessIdentity(signingID: "com.apple.mail", teamID: nil, signer: .apple,
                                             path: "/System/Applications/Mail.app/Contents/MacOS/Mail", cdhash: "a11c0d", bundleID: "com.apple.mail")
    public static let terminal = ProcessIdentity(signingID: "com.apple.Terminal", teamID: nil, signer: .apple,
                                                 path: "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal", cdhash: "7e3a11",
                                                 bundleID: "com.apple.Terminal")
    public static let curl = ProcessIdentity(signingID: "com.apple.curl", teamID: nil, signer: .apple, path: "/usr/bin/curl", cdhash: "c0ffee")
    public static let softwareUpdate = ProcessIdentity(signingID: "com.apple.softwareupdated", teamID: nil, signer: .apple,
                                                       path: "/System/Library/PrivateFrameworks/SoftwareUpdate.framework/Versions/A/Resources/softwareupdated",
                                                       cdhash: "50f7a2")
    public static let mDNSResponder = ProcessIdentity(signingID: "com.apple.mDNSResponder", teamID: nil, signer: .apple,
                                                      path: "/usr/sbin/mDNSResponder", cdhash: "d45e01")
    public static let sshd = ProcessIdentity(signingID: "com.apple.sshd-session", teamID: nil, signer: .apple,
                                             path: "/usr/libexec/sshd-session", cdhash: "55ad01")
    public static let guardDog = ProcessIdentity(signingID: "com.pugglesoft.GuardDog", teamID: "PNQZ3UU9R9", signer: .developerID,
                                                 path: "/Applications/GuardDog.app/Contents/MacOS/GuardDog", cdhash: "9d0901", bundleID: "com.pugglesoft.GuardDog")
    public static let puggleDocs = ProcessIdentity(signingID: "com.pugglesoft.PuggleDocs", teamID: "PNQZ3UU9R9", signer: .developerID,
                                                   path: "/Applications/PuggleDocs.app/Contents/MacOS/PuggleDocs", cdhash: "d0c501",
                                                   bundleID: "com.pugglesoft.PuggleDocs")
    public static let syncTool = ProcessIdentity(signingID: "sync-tool", teamID: nil, signer: .adHoc, path: "/Users/Shared/bin/sync-tool", cdhash: "ad40c1")
    /// macOS's IKEv2 VPN provider, an app extension: its tunnel carries other apps' traffic again.
    public static let vpnTunnel = ProcessIdentity(
        signingID: "com.apple.NetworkExtension.IKEv2Provider", teamID: nil, signer: .apple,
        path: "/System/Library/Frameworks/NetworkExtension.framework/PlugIns/NEIKEv2Provider.appex/Contents/MacOS/NEIKEv2Provider",
        cdhash: "1c2e5a", bundleID: "com.apple.NetworkExtension.IKEv2Provider")

    /// A connection the sample makes now and then: who, where, how, and how much traffic it carries each second.
    struct Pattern: Sendable {
        var app: ProcessIdentity
        var via: ProcessIdentity?
        var host: String?
        var address: String
        var port: UInt16
        var transport: TransportProtocol = .tcp
        var direction: FlowDirection = .outgoing
        /// Bytes per second, received and sent, at their busiest.
        var receiveRate: UInt64
        var sendRate: UInt64
        /// How long a connection lasts, in seconds.
        var lifetime: ClosedRange<Double>
    }

    /// The rules the sample starts with: GuardDog's own, and the kind people make (an app allowed everywhere, one allowed
    /// to its mail servers, a download tool denied one host, a rule made silently waiting for review, a temporary one,
    /// a sound for the sync tool). No rule decides for the ad-hoc signed sync tool, so it's asked about.
    public static func rules(now: Date) -> [Rule] {
        let month = now.addingTimeInterval(-30 * 24 * 60 * 60)
        return FactoryRules.all(teamID: "PNQZ3UU9R9", now: month) + [
            Rule(id: UUID(uuidString: "5A3B1E00-0001-4000-8000-000000000001")!, process: .program(ProgramMatch(identity: safari)),
                 action: .allow, origin: .alert, created: month.addingTimeInterval(600), lastUsed: now, useCount: 412),
            Rule(id: UUID(uuidString: "5A3B1E00-0002-4000-8000-000000000002")!, process: .program(ProgramMatch(identity: mail)),
                 remote: .domains(["mail.example.net"]), action: .allow, origin: .alert, created: month.addingTimeInterval(900),
                 lastUsed: now, useCount: 88),
            Rule(id: UUID(uuidString: "5A3B1E00-0003-4000-8000-000000000003")!,
                 process: .program(ProgramMatch(identity: terminal, via: curl)), remote: .hosts(["example.com"]), action: .deny,
                 notes: "Scripts shouldn’t fetch from here.", origin: .user, created: now.addingTimeInterval(-3 * 24 * 60 * 60), useCount: 9),
            Rule(id: UUID(uuidString: "5A3B1E00-0004-4000-8000-000000000004")!, process: .program(ProgramMatch(identity: puggleDocs)),
                 remote: .domains(["github.com"]), ports: .single(443), transport: .tcp, action: .allow, needsReview: true,
                 origin: .silentMode, created: now.addingTimeInterval(-2 * 60 * 60), lastUsed: now, useCount: 3),
            Rule(id: UUID(uuidString: "5A3B1E00-0005-4000-8000-000000000005")!,
                 process: .program(ProgramMatch(identity: terminal, via: curl)), remote: .addresses(["203.0.113.0/24"]),
                 action: .allow, lifetime: .until(now.addingTimeInterval(45 * 60)), origin: .alert, created: now.addingTimeInterval(-15 * 60)),
            Rule(id: UUID(uuidString: "5A3B1E00-00C1-4000-8000-0000000000C1")!, process: .program(ProgramMatch(identity: syncTool)),
                 direction: .both, action: .playSound, notes: "A drip for each sync.", origin: .user,
                 created: now.addingTimeInterval(-6 * 24 * 60 * 60), lastUsed: now, useCount: 57, sound: "drip"),
        ]
    }

    /// Every app in the sample, once each.
    public static var apps: [ProcessIdentity] {
        var seen = Set<String>()
        return (patterns.map(\.app) + [tunnel.app]).filter { seen.insert($0.key).inserted }
    }

    /// The VPN's tunnel: one long connection at a time, kept apart from `patterns` (with its own random numbers) so the
    /// rest of the sample stays as it was.
    static let tunnel = Pattern(app: vpnTunnel, host: "vpn.example.net", address: "198.51.100.60", port: 4500, transport: .udp,
                                receiveRate: 160_000, sendRate: 40_000, lifetime: 900...3_600)

    static let patterns: [Pattern] = [
        Pattern(app: safari, via: webKitNetworking, host: "www.example.com", address: "192.0.2.10", port: 443, receiveRate: 180_000, sendRate: 6_000, lifetime: 8...40),
        Pattern(app: safari, via: webKitNetworking, host: "static.example.com", address: "192.0.2.11", port: 443, receiveRate: 420_000, sendRate: 3_000, lifetime: 4...20),
        Pattern(app: safari, via: webKitNetworking, host: "video.example.org", address: "2001:db8::20", port: 443, transport: .udp, receiveRate: 1_400_000, sendRate: 20_000, lifetime: 20...90),
        Pattern(app: safari, via: webKitNetworking, host: "www.pugglesoft.com", address: "198.51.100.40", port: 443, receiveRate: 90_000, sendRate: 4_000, lifetime: 5...25),
        Pattern(app: mail, host: "imap.mail.example.net", address: "198.51.100.25", port: 993, receiveRate: 40_000, sendRate: 2_000, lifetime: 60...300),
        Pattern(app: mail, host: "smtp.mail.example.net", address: "198.51.100.26", port: 587, receiveRate: 2_000, sendRate: 60_000, lifetime: 3...10),
        Pattern(app: terminal, via: curl, host: "example.com", address: "192.0.2.80", port: 443, receiveRate: 30_000, sendRate: 1_000, lifetime: 1...3),
        Pattern(app: softwareUpdate, host: "swscan.apple.com", address: "203.0.113.50", port: 443, receiveRate: 250_000, sendRate: 5_000, lifetime: 5...15),
        Pattern(app: mDNSResponder, host: nil, address: "192.168.1.1", port: 53, transport: .udp, receiveRate: 600, sendRate: 300, lifetime: 0.2...1),
        Pattern(app: sshd, host: nil, address: "192.168.1.20", port: 22, direction: .incoming, receiveRate: 3_000, sendRate: 9_000, lifetime: 120...600),
        Pattern(app: guardDog, host: "github.com", address: "203.0.113.90", port: 443, receiveRate: 12_000, sendRate: 1_500, lifetime: 1...3),
        Pattern(app: puggleDocs, host: "github.com", address: "203.0.113.90", port: 443, receiveRate: 12_000, sendRate: 1_500, lifetime: 1...3),
        Pattern(app: syncTool, host: nil, address: "203.0.113.7", port: 8443, receiveRate: 80_000, sendRate: 300_000, lifetime: 10...60),
        // On the sample's ad server list: denied.
        Pattern(app: safari, via: webKitNetworking, host: "ads.example.net", address: "192.0.2.66", port: 443, receiveRate: 8_000, sendRate: 2_000, lifetime: 1...4),
    ]

    /// Where the sample's addresses are, as a location database would say: they're set aside for examples, so the real
    /// one knows nothing of them. The organizations are made up; the places are real towns and cities.
    public static let geo: [String: GeoInfo] = [
        "192.0.2.10": GeoInfo(country: "US", asn: 64500, organization: "Example Hosting",
                              place: GeoPlace(city: "Ashburn", region: "Virginia", latitude: 39.0438, longitude: -77.4874)),
        "192.0.2.11": GeoInfo(country: "US", asn: 64501, organization: "Example CDN",
                              place: GeoPlace(city: "San Jose", region: "California", latitude: 37.3394, longitude: -121.895)),
        "2001:db8::20": GeoInfo(country: "NL", asn: 64502, organization: "Example Video BV",
                              place: GeoPlace(city: "Amsterdam", region: "North Holland", latitude: 52.374, longitude: 4.8897)),
        "198.51.100.40": GeoInfo(country: "DE", asn: 64503, organization: "Example Web GmbH",
                              place: GeoPlace(city: "Frankfurt am Main", region: "Hesse", latitude: 50.1109, longitude: 8.6821)),
        "198.51.100.25": GeoInfo(country: "CH", asn: 64504, organization: "Example Mail AG",
                              place: GeoPlace(city: "Zurich", region: "Zurich", latitude: 47.3769, longitude: 8.5417)),
        "198.51.100.26": GeoInfo(country: "CH", asn: 64504, organization: "Example Mail AG",
                              place: GeoPlace(city: "Zurich", region: "Zurich", latitude: 47.3769, longitude: 8.5417)),
        "192.0.2.80": GeoInfo(country: "GB", asn: 64505, organization: "Example Networks Ltd",
                              place: GeoPlace(city: "London", region: "England", latitude: 51.5074, longitude: -0.1278)),
        "203.0.113.50": GeoInfo(country: "US", asn: 64506, organization: "Example Updates",
                              place: GeoPlace(city: "Cupertino", region: "California", latitude: 37.323, longitude: -122.0322)),
        "203.0.113.90": GeoInfo(country: "US", asn: 64507, organization: "Example Code Hosting",
                              place: GeoPlace(city: "San Francisco", region: "California", latitude: 37.7749, longitude: -122.4194)),
        "203.0.113.7": GeoInfo(country: "SG", asn: 64508, organization: "Example Cloud Pte",
                              place: GeoPlace(city: "Singapore", region: "Singapore", latitude: 1.2897, longitude: 103.8501)),
        "192.0.2.66": GeoInfo(country: "US", asn: 64509, organization: "Example Ad Network",
                              place: GeoPlace(city: "New York", region: "New York", latitude: 40.7128, longitude: -74.006)),
        "198.51.100.60": GeoInfo(country: "SE", asn: 64510, organization: "Example VPN AB",
                              place: GeoPlace(city: "Stockholm", region: "Stockholm County", latitude: 59.3293, longitude: 18.0686)),
    ]

    /// Fills a history with the sample's traffic over the `days` before `now`: busier by day than by night, with the
    /// connections the sample's rules deny denied. The same every time.
    public static func seedHistory(_ store: HistoryStore, now: Date, days: Int) throws {
        var random = SplitMix64(seed: 0x6869_7374_6F72_79)
        var tunnelRandom = SplitMix64(seed: 0x7475_6E6E_656C)
        var recorder = HistoryRecorder()
        let denied = UUID(uuidString: "5A3B1E00-0003-4000-8000-000000000003")!
        let hours = days * 24
        let calendar = Calendar(identifier: .gregorian)
        let start = now.addingTimeInterval(-Double(hours) * 3_600)
        for hour in 0..<hours {
            let base = start.addingTimeInterval(Double(hour) * 3_600)
            let local = calendar.component(.hour, from: base)
            let busy = (8...22).contains(local) ? 1.0 : 0.25
            for pattern in patterns {
                let count = Int(Double(random.next(in: 1...4)) * busy + 0.5)
                for _ in 0..<count {
                    let at = base.addingTimeInterval(Double(random.next(in: 0...3_500)))
                    guard at < now.addingTimeInterval(-60) else { continue }
                    let id = UUID(uuid: random.uuid())
                    let facts = FlowFacts(id: id, started: at, direction: pattern.direction, transport: pattern.transport,
                                          remote: NetworkEndpoint(address: pattern.address, port: pattern.direction == .incoming ? 50_000 : pattern.port),
                                          local: nil, remoteHostname: pattern.host, app: pattern.app, via: pattern.via, pid: 400)
                    let isDenied = pattern.app == terminal && pattern.host == "example.com"
                    let isListed = pattern.host == "ads.example.net"
                    let verdict = isDenied ? FlowVerdict(.denied, .rule, rule: denied)
                        : isListed ? FlowVerdict(.denied, .blocklist, entry: "ads.example.net") : FlowVerdict(.allowed, .rule, rule: nil)
                    recorder.started(facts, verdict: verdict)
                    guard !isDenied, !isListed else { continue }
                    let seconds = min(pattern.lifetime.upperBound, 120) * Double(random.next(in: 20...100)) / 100
                    let share = seconds * Double(random.next(in: 10...60)) / 100
                    recorder.traffic(id, received: UInt64(Double(pattern.receiveRate) * share), sent: UInt64(Double(pattern.sendRate) * share),
                                     at: at.addingTimeInterval(seconds), closed: true)
                }
            }
            // The VPN's tunnel, once an hour, by day.
            let at = base.addingTimeInterval(Double(tunnelRandom.next(in: 0...1_800)))
            if busy == 1, at < now.addingTimeInterval(-60) {
                let id = UUID(uuid: tunnelRandom.uuid())
                let facts = FlowFacts(id: id, started: at, direction: .outgoing, transport: tunnel.transport,
                                      remote: NetworkEndpoint(address: tunnel.address, port: tunnel.port), local: nil,
                                      remoteHostname: tunnel.host, app: tunnel.app, via: nil, pid: 380)
                recorder.started(facts, verdict: FlowVerdict(.allowed, .rule, rule: nil))
                let seconds = Double(tunnelRandom.next(in: 600...1_700))
                let share = seconds * Double(tunnelRandom.next(in: 10...40)) / 100
                recorder.traffic(id, received: UInt64(Double(tunnel.receiveRate) * share), sent: UInt64(Double(tunnel.sendRate) * share),
                                 at: at.addingTimeInterval(seconds), closed: true)
            }
            if hour % 24 == 23 || hour == hours - 1 { try store.write(recorder.takeBatch(now: base)) }
        }
    }

    private struct Running: Sendable {
        var record: FlowRecord
        var pattern: Int
        var ends: Date
        var intensity: Double
    }

    private var random: SplitMix64
    private var running: [UUID: Running] = [:]
    private var closedLately: [FlowRecord] = []
    /// The VPN's tunnel, and when the next one opens once it closes.
    private var tunnelRandom: SplitMix64
    private var tunnelFlow: Running?
    private var nextTunnel = Date.distantPast

    public init(seed: UInt64 = 0x6775_6172_6464_6F67) {
        random = SplitMix64(seed: seed)
        tunnelRandom = SplitMix64(seed: seed ^ 0x7475_6E6E_656C)
    }

    /// Starts the sample at `now`: every pattern has had a connection lately (some closed, some still open), so the
    /// Monitor starts out full. Returns them, as a filter's snapshot would.
    public mutating func start(now: Date) -> [FlowRecord] {
        running = [:]
        closedLately = []
        for (index, pattern) in Self.patterns.enumerated() {
            let count = index % 3 == 0 ? 2 : 1
            for copy in 0..<count {
                let age = Double(random.next(in: 10...600))
                var flow = open(index, at: now.addingTimeInterval(-age))
                let carried = UInt64(min(age, (pattern.lifetime.upperBound)) * flow.intensity)
                flow.record.traffic.received = pattern.receiveRate * carried / 4
                flow.record.traffic.sent = pattern.sendRate * carried / 4
                flow.record.traffic.at = now.addingTimeInterval(-Double(copy))
                if copy == 1 || flow.ends < now {
                    flow.record.closed = min(flow.ends, now)
                    closedLately.append(flow.record)
                } else {
                    running[flow.record.facts.id] = flow
                }
            }
        }
        var tunnel = openTunnel(at: now.addingTimeInterval(-Double(tunnelRandom.next(in: 120...600))))
        let carried = UInt64(now.timeIntervalSince(tunnel.record.facts.started) * tunnel.intensity)
        tunnel.record.traffic.received = Self.tunnel.receiveRate * carried / 4
        tunnel.record.traffic.sent = Self.tunnel.sendRate * carried / 4
        tunnel.record.traffic.at = now
        tunnelFlow = tunnel
        return closedLately + running.values.map(\.record) + [tunnel.record]
    }

    /// What happened in the `seconds` before `now`: traffic on the open connections, some closing, a few new ones.
    public mutating func tick(now: Date, seconds: Double = 1) -> [FilterEvent] {
        var events: [FilterEvent] = []
        for (id, var flow) in running.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
            let pattern = Self.patterns[flow.pattern]
            let share = seconds * flow.intensity * Double(random.next(in: 40...100)) / 100
            flow.record.traffic.received += UInt64(Double(pattern.receiveRate) * share)
            flow.record.traffic.sent += UInt64(Double(pattern.sendRate) * share)
            flow.record.traffic.at = now
            if flow.ends <= now {
                flow.record.closed = now
                events.append(.closed(flow.record.traffic))
                running.removeValue(forKey: id)
            } else {
                events.append(.traffic(flow.record.traffic))
                running[id] = flow
            }
        }
        // About one new connection a second.
        let newCount = Int(random.next(in: 0...2))
        for _ in 0..<newCount {
            let index = Int(random.next(in: 0...UInt64(Self.patterns.count - 1)))
            let flow = open(index, at: now)
            running[flow.record.facts.id] = flow
            events.append(.opened(flow.record.facts, .watching))
        }
        if var tunnel = tunnelFlow {
            let share = seconds * tunnel.intensity * Double(tunnelRandom.next(in: 40...100)) / 100
            tunnel.record.traffic.received += UInt64(Double(Self.tunnel.receiveRate) * share)
            tunnel.record.traffic.sent += UInt64(Double(Self.tunnel.sendRate) * share)
            tunnel.record.traffic.at = now
            if tunnel.ends <= now {
                tunnel.record.closed = now
                events.append(.closed(tunnel.record.traffic))
                tunnelFlow = nil
                nextTunnel = now.addingTimeInterval(Double(tunnelRandom.next(in: 2...10)))
            } else {
                events.append(.traffic(tunnel.record.traffic))
                tunnelFlow = tunnel
            }
        } else if now >= nextTunnel {
            let tunnel = openTunnel(at: now)
            tunnelFlow = tunnel
            events.append(.opened(tunnel.record.facts, .watching))
        }
        return events
    }

    private mutating func openTunnel(at date: Date) -> Running {
        let pattern = Self.tunnel
        let id = UUID(uuid: tunnelRandom.uuid())
        let localPort = UInt16(tunnelRandom.next(in: 49152...65535))
        let facts = FlowFacts(id: id, started: date, direction: .outgoing, transport: pattern.transport,
                              remote: NetworkEndpoint(address: pattern.address, port: pattern.port),
                              local: NetworkEndpoint(address: "192.168.1.5", port: localPort), remoteHostname: pattern.host,
                              app: pattern.app, via: nil, pid: Int32(tunnelRandom.next(in: 300...9000)))
        let lifetime = pattern.lifetime.lowerBound + (pattern.lifetime.upperBound - pattern.lifetime.lowerBound) * Double(tunnelRandom.next(in: 0...1000)) / 1000
        return Running(record: FlowRecord(facts: facts, traffic: FlowTraffic(id: id, received: 0, sent: 0, at: date), closed: nil),
                       pattern: -1, ends: date.addingTimeInterval(lifetime), intensity: Double(tunnelRandom.next(in: 30...100)) / 100)
    }

    private mutating func open(_ index: Int, at date: Date) -> Running {
        let pattern = Self.patterns[index]
        let id = UUID(uuid: random.uuid())
        let localPort = UInt16(random.next(in: 49152...65535))
        let facts = FlowFacts(id: id, started: date, direction: pattern.direction, transport: pattern.transport,
                              remote: NetworkEndpoint(address: pattern.address, port: pattern.direction == .incoming ? localPort : pattern.port),
                              local: NetworkEndpoint(address: pattern.address.contains(":") ? "2001:db8::5" : "192.168.1.5",
                                                     port: pattern.direction == .incoming ? pattern.port : localPort),
                              remoteHostname: pattern.host, app: pattern.app, via: pattern.via, pid: Int32(random.next(in: 300...9000)))
        let lifetime = pattern.lifetime.lowerBound + (pattern.lifetime.upperBound - pattern.lifetime.lowerBound) * Double(random.next(in: 0...1000)) / 1000
        let traffic = FlowTraffic(id: id, received: 0, sent: 0, at: date)
        return Running(record: FlowRecord(facts: facts, traffic: traffic, closed: nil), pattern: index,
                       ends: date.addingTimeInterval(lifetime), intensity: Double(random.next(in: 20...100)) / 100)
    }
}

/// A small, fast random number generator with a seed, so the sample is the same every run.
struct SplitMix64: Sendable {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func next(in range: ClosedRange<UInt64>) -> UInt64 {
        range.lowerBound + next() % (range.upperBound - range.lowerBound + 1)
    }

    mutating func uuid() -> uuid_t {
        let a = next(), b = next()
        var bytes = [UInt8](repeating: 0, count: 16)
        for i in 0..<8 {
            bytes[i] = UInt8(truncatingIfNeeded: a >> (8 * i))
            bytes[8 + i] = UInt8(truncatingIfNeeded: b >> (8 * i))
        }
        bytes[6] = (bytes[6] & 0x0F) | 0x40
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15])
    }
}
