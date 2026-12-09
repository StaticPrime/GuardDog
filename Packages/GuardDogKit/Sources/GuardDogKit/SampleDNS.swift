import Foundation
import os

extension SampleTraffic {
    /// The sample's DNS settings: encrypted lookups to two servers from the catalog, listed names answered "no such
    /// domain", and the router's own names left to it.
    public static var dnsSettings: DNSSettings {
        DNSSettings(isOn: true,
                    servers: [DNSServer(name: "Quad9", transport: .https, url: URL(string: "https://dns.quad9.net/dns-query"),
                                        addresses: ["9.9.9.9", "149.112.112.112"], catalogID: "quad9"),
                              DNSServer(name: "Cloudflare", transport: .tls, host: "one.one.one.one",
                                        addresses: ["1.1.1.1", "1.0.0.1"], catalogID: "cloudflare")],
                    whenUnreachable: .networkServers, blocksListedNames: true, exceptions: ["fritz.box"])
    }

    /// The lookups one made-up app makes, and how they went.
    private struct Lookup {
        var app: ProcessIdentity
        var name: String
        var type: String = "A"
        var addresses: [String] = []
        var route: DNSRouteReason?
        var noSuchName = false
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
        Lookup(app: syncTool, name: "old-mirror.example", noSuchName: true, milliseconds: 29),
    ]

    /// Now and then a server doesn't answer: twice, a while ago (so the last five minutes look healthy).
    private static let failing = Lookup(app: syncTool, name: "sync.example.org", failure: "The server didn’t answer in time.", milliseconds: 4_000)

    /// Ten minutes of made-up lookups, as the DNS proxy would have logged them, ending `now`. `blocked` says which
    /// names a list covers (and so are answered "no such domain"): the sample's own rules decide.
    public static func dnsActivity(settings: DNSSettings, now: Date,
                                   blocked: (String, ProcessIdentity) -> String?) -> DNSActivity {
        let clock = SampleClock()
        let activity = DNSActivity(clock: { clock.now })
        var random = SeededRandom(seed: 7)
        clock.set(now.addingTimeInterval(-600))
        activity.setRunning(settings.isOn)
        activity.setServers(settings.servers)
        activity.setNetworkServers(["192.168.1.1"])
        guard settings.isOn else {
            clock.set(nil)
            return activity
        }
        var date = now.addingTimeInterval(-600)
        var failures = [now.addingTimeInterval(-540), now.addingTimeInterval(-430)]
        while date < now {
            var lookup = lookups[Int(random.next() % UInt64(lookups.count))]
            if let next = failures.first, date >= next {
                failures.removeFirst()
                lookup = failing
            }
            clock.set(date)
            let server = settings.servers.isEmpty ? nil : Int(random.next() % 10) < 8 || settings.servers.count == 1 ? 0 : 1
            let jitter = Double(random.next() % 9)
            var outcome: DNSOutcome
            var answeredBy = settings.servers.first?.title ?? DNSRouteReason.networkServers.title
            var encrypted = settings.servers.first?.transport.isEncrypted ?? false
            var fellBack = false
            if let entry = settings.blocksListedNames ? blocked(lookup.name, lookup.app) : nil {
                outcome = .blocked(entry)
                answeredBy = "GuardDog"
                encrypted = true
            } else if let route = lookup.route {
                outcome = .answered(lookup.addresses)
                answeredBy = route.title
                encrypted = false
            } else if let failure = lookup.failure {
                if let index = server { activity.failed(index, reason: failure) }
                fellBack = settings.whenUnreachable == .networkServers
                if fellBack {
                    outcome = .answered(["198.51.100.77"])
                    answeredBy = DNSRouteReason.unreachable.title
                    encrypted = false
                } else {
                    // As the proxy logs it: no one answered, and nothing went out unencrypted.
                    outcome = .failed(failure)
                    answeredBy = "Nobody"
                    encrypted = true
                }
            } else {
                outcome = lookup.noSuchName ? .noSuchName : .answered(lookup.addresses)
                if let index = server {
                    activity.succeeded(index, milliseconds: lookup.milliseconds + jitter)
                    answeredBy = settings.servers[index].title
                    encrypted = settings.servers[index].transport.isEncrypted
                }
            }
            let entry = DNSLogEntry(id: UUID(uuidString: String(format: "D0D0D0D0-0000-4000-8000-%012llx", random.next() % 0xFFFF_FFFF_FFFF)) ?? UUID(),
                                    date: date, app: lookup.app, name: lookup.name, type: lookup.type, outcome: outcome, answeredBy: answeredBy,
                                    encrypted: encrypted, milliseconds: outcome.isBlocked ? 0.1 : lookup.milliseconds + jitter)
            activity.record(entry, fellBack: fellBack)
            date.addTimeInterval(2 + Double(random.next() % 9))
        }
        clock.set(nil)
        return activity
    }

    /// What testing a server says in the sample: servers from the catalog answer; others don't.
    public static func dnsTest(_ server: DNSServer) -> DNSTestResult {
        if let problem = server.problem { return DNSTestResult(succeeded: false, message: problem) }
        guard server.catalogID != nil else {
            return DNSTestResult(succeeded: false, message: "A server with that name couldn’t be found.")
        }
        return DNSTestResult(succeeded: true, milliseconds: server.transport == .plain ? 12 : 24, addresses: ["93.184.215.14"],
                             message: "The server answered.")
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
