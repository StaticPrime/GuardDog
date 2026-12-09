import Foundation
import os

extension SampleTraffic {
    public static let intranetExceptionID = UUID(uuidString: "5A3B1E00-0401-4000-8000-000000000401")!
    public static let hotspotExceptionID = UUID(uuidString: "5A3B1E00-0402-4000-8000-000000000402")!
    /// The home network's own DNS server (its router), and the server the intranet's names go to.
    public static let networkDNS = "192.168.1.1"
    public static let intranetDNS = "192.168.1.53"
    /// This Mac's address on the home network.
    static let localAddress = "192.168.1.20"

    /// The sample's DNS settings: encrypted lookups to two servers from the catalog, listed names answered "no such
    /// domain", the router's own names left to it, an intranet's names sent to its own server, and a café's sign-in
    /// page's to the network's while the Public Wi-Fi profile is on.
    public static var dnsSettings: DNSSettings {
        DNSSettings(isOn: true,
                    servers: [DNSServer(name: "Quad9", transport: .https, url: URL(string: "https://dns.quad9.net/dns-query"),
                                        addresses: ["9.9.9.9", "149.112.112.112"], catalogID: "quad9"),
                              DNSServer(name: "Cloudflare", transport: .tls, host: "one.one.one.one",
                                        addresses: ["1.1.1.1", "1.0.0.1"], catalogID: "cloudflare")],
                    whenUnreachable: .networkServers, blocksListedNames: true,
                    exceptions: ["fritz.box",
                                 DNSException(id: intranetExceptionID, domain: "intranet.example.com", server: intranetDNS),
                                 DNSException(id: hotspotExceptionID, domain: "hotspot.example.net", profileID: publicWiFiID)])
    }

    /// The lookups one made-up app makes, and how they went.
    private struct Lookup {
        var app: ProcessIdentity
        var name: String
        var type: String = "A"
        var addresses: [String] = []
        var route: DNSRouteReason?
        var noSuchName = false
        /// The server answered with an error: 2, it couldn't find an answer.
        var serverError: UInt8?
        var failure: String?
        var milliseconds: Double
    }

    private static let lookups: [Lookup] = [
        Lookup(app: safari, name: "www.example.com", addresses: ["192.0.2.10"], milliseconds: 18),
        Lookup(app: safari, name: "www.example.com", type: "AAAA", addresses: ["2001:db8::10"], milliseconds: 19),
        Lookup(app: safari, name: "www.example.com", type: "HTTPS", milliseconds: 21),
        Lookup(app: safari, name: "static.example.com", addresses: ["192.0.2.11"], milliseconds: 22),
        Lookup(app: safari, name: "video.example.org", type: "AAAA", addresses: ["2001:db8::20"], milliseconds: 31),
        Lookup(app: safari, name: "www.pugglesoft.com", addresses: ["198.51.100.40"], milliseconds: 26),
        Lookup(app: safari, name: "ads.example.net", milliseconds: 0),
        Lookup(app: mail, name: "imap.mail.example.net", addresses: ["198.51.100.25"], milliseconds: 24),
        Lookup(app: mail, name: "smtp.mail.example.net", addresses: ["198.51.100.26"], milliseconds: 27),
        Lookup(app: curl, name: "example.com", addresses: ["192.0.2.80"], milliseconds: 17),
        Lookup(app: softwareUpdate, name: "swscan.apple.com", addresses: ["203.0.113.50"], milliseconds: 35),
        Lookup(app: guardDog, name: "github.com", addresses: ["203.0.113.90"], milliseconds: 23),
        Lookup(app: puggleDocs, name: "github.com", addresses: ["203.0.113.90"], milliseconds: 25),
        Lookup(app: safari, name: "printer.local", addresses: ["192.168.1.30"], route: .localName, milliseconds: 4),
        Lookup(app: safari, name: "fritz.box", addresses: ["192.168.1.1"], route: .exception, milliseconds: 3),
        Lookup(app: safari, name: "wiki.intranet.example.com", addresses: ["192.168.1.60"], route: .exceptionServer, milliseconds: 6),
        Lookup(app: syncTool, name: "old-mirror.example", noSuchName: true, milliseconds: 29),
        Lookup(app: curl, name: "status.example.org", serverError: 2, milliseconds: 38),
    ]

    /// Now and then a server doesn't answer: twice, a while ago (so the last five minutes look healthy).
    private static let failing = Lookup(app: syncTool, name: "sync.example.org", failure: "The server didn’t answer in time.", milliseconds: 4_000)

    /// Ten minutes of made-up lookups, as the DNS proxy would have logged them, ending `now`: with each server's
    /// connections (kept open while they're used, a new one after a while without), and the servers asked unencrypted.
    /// `blocked` says which names a list covers (and so are answered "no such domain"): the sample's own rules decide.
    public static func dnsActivity(settings: DNSSettings, now: Date,
                                   blocked: (String, ProcessIdentity) -> String?) -> DNSActivity {
        let clock = SampleClock()
        let activity = DNSActivity(clock: { clock.now })
        var random = SeededRandom(seed: 7)
        let start = now.addingTimeInterval(-600)
        clock.set(start)
        activity.setRunning(settings.isOn)
        activity.setServers(settings.servers)
        activity.setNetworkServers([networkDNS])
        guard settings.isOn else {
            clock.set(nil)
            return activity
        }
        var date = start
        var failures = [now.addingTimeInterval(-540), now.addingTimeInterval(-430)]
        var lastUsed: [Int: Date] = [:]
        // A local port for each new connection, the same every time.
        var port = 52_100
        func connection(to address: String?, port remotePort: UInt16, transport: DNSTransport?, at date: Date) -> DNSConnectionDetails {
            port += 7
            return DNSConnectionDetails(local: DNSConnectionDetails.endpoint(localAddress, port: UInt16(port)),
                                        remote: address.map { DNSConnectionDetails.endpoint($0, port: remotePort) }, connectedAt: date,
                                        httpVersion: transport == .https ? "HTTP/2" : nil,
                                        tlsVersion: transport?.isEncrypted == true ? "TLS 1.3" : nil)
        }
        /// A lookup sent to a chosen server: on its open connection, or a new one when it's been idle too long.
        func send(to index: Int) {
            let server = settings.servers[index]
            let idle: TimeInterval = server.transport == .https ? 90 : 30
            let reused = lastUsed[index].map { date.timeIntervalSince($0) < idle } ?? false
            lastUsed[index] = date
            activity.sent(to: server, reused: reused,
                          connection: reused ? nil : connection(to: server.addresses.first, port: server.effectivePort, transport: server.transport, at: date))
        }
        func plain(_ address: String, _ role: DNSStatusReport.PlainServer.Role, took: Double) {
            activity.plainLookup(address, role: role, milliseconds: took, failure: nil,
                                 connection: connection(to: address, port: 53, transport: nil, at: date))
        }
        while date < now {
            var lookup = lookups[Int(random.next() % UInt64(lookups.count))]
            if let next = failures.first, date >= next {
                failures.removeFirst()
                lookup = failing
            }
            clock.set(date)
            let server = settings.servers.isEmpty ? nil : Int(random.next() % 10) < 8 || settings.servers.count == 1 ? 0 : 1
            let jitter = Double(random.next() % 9)
            let took = lookup.milliseconds + jitter
            var outcome: DNSOutcome
            var answeredBy = settings.servers.first?.title ?? DNSRouteReason.networkServers.title
            var encrypted = settings.servers.first?.transport.isEncrypted ?? false
            var fellBack = false
            var code: UInt8?
            var plainServer: String?
            var winner: Int?
            if let entry = settings.blocksListedNames ? blocked(lookup.name, lookup.app) : nil {
                outcome = .blocked(entry)
                answeredBy = "GuardDog"
                encrypted = true
            } else if let route = lookup.route {
                outcome = .answered(lookup.addresses)
                code = 0
                answeredBy = route.title
                encrypted = false
                let address = route == .exceptionServer ? intranetDNS : networkDNS
                plainServer = address
                plain(address, DNSStatusReport.PlainServer.Role(route), took: took)
            } else if let failure = lookup.failure {
                if let index = server {
                    send(to: index)
                    activity.failed(index, reason: failure)
                }
                fellBack = settings.whenUnreachable == .networkServers
                if fellBack {
                    outcome = .answered(["198.51.100.77"])
                    code = 0
                    answeredBy = DNSRouteReason.unreachable.title
                    encrypted = false
                    plainServer = networkDNS
                    plain(networkDNS, .network, took: 21 + jitter)
                } else {
                    // As the proxy logs it: no one answered, and nothing went out unencrypted.
                    outcome = .failed(failure)
                    answeredBy = "Nobody"
                    encrypted = true
                }
            } else {
                outcome = lookup.noSuchName ? .noSuchName : .answered(lookup.addresses)
                code = lookup.serverError ?? (lookup.noSuchName ? 3 : 0)
                if let index = server {
                    send(to: index)
                    activity.succeeded(index, milliseconds: took)
                    answeredBy = settings.servers[index].title
                    encrypted = settings.servers[index].transport.isEncrypted
                    winner = index
                }
            }
            let entry = DNSLogEntry(id: UUID(uuidString: String(format: "D0D0D0D0-0000-4000-8000-%012llx", random.next() % 0xFFFF_FFFF_FFFF)) ?? UUID(),
                                    date: date, app: lookup.app, name: lookup.name, type: lookup.type, outcome: outcome, answeredBy: answeredBy,
                                    encrypted: encrypted, milliseconds: outcome.isBlocked ? 0.1 : took + (fellBack ? 21 : 0),
                                    responseCode: code, server: plainServer)
            activity.record(entry, fellBack: fellBack, answeredBy: winner)
            date.addTimeInterval(2 + Double(random.next() % 9))
        }
        clock.set(nil)
        return activity
    }

    /// What testing a server says in the sample: servers from the catalog answer; others don't.
    public static func dnsTest(_ server: DNSServer) -> DNSTestResult {
        dnsTest(server, name: DNSTestName.wellKnown)
    }

    /// What testing a server with a name says in the sample: servers from the catalog answer, with the sample's address
    /// for a name it knows, "no such domain" for a made-up name, and an address in a range set aside for examples for
    /// any other; servers not from the catalog can't be found.
    public static func dnsTest(_ server: DNSServer, name: String) -> DNSTestResult {
        if let problem = server.problem { return DNSTestResult(succeeded: false, message: problem, name: name) }
        guard server.catalogID != nil else {
            return DNSTestResult(succeeded: false, message: "A server with that name couldn’t be found.", name: name)
        }
        let took: Double = server.transport == .plain ? 12 : 24
        if name == DNSTestName.wellKnown {
            return DNSTestResult(succeeded: true, milliseconds: took, addresses: ["93.184.215.14"], message: "The server answered.", name: name)
        }
        if let known = lookups.first(where: { $0.name == name && !$0.addresses.isEmpty && $0.route == nil }) {
            return DNSTestResult(succeeded: true, milliseconds: took, addresses: known.addresses, message: "The server answered.", name: name)
        }
        if DNSRouting.covers(DNSTestName.randomDomain, name) {
            // Not cached anywhere: the server asked the example domain's own servers, which said there's no such name.
            return DNSTestResult(succeeded: true, milliseconds: took + 31, message: "The server says \(name) doesn’t exist.", name: name,
                                 noSuchName: true)
        }
        let hash = name.utf8.reduce(UInt32(2_166_136_261)) { ($0 ^ UInt32($1)) &* 16_777_619 }
        return DNSTestResult(succeeded: true, milliseconds: took + 17, addresses: ["198.51.100.\(1 + hash % 254)"], message: "The server answered.",
                             name: name)
    }
}

/// A clock the sample sets while it makes up the past, then lets run.
private final class SampleClock: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock()
    private var fixed: Date?

    var now: Date { lock.withLock { fixed } ?? Date() }

    func set(_ date: Date?) { lock.withLock { fixed = date } }
}

/// The same numbers every time for one seed (SplitMix64), for made-up data that doesn't change between runs.
private struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
