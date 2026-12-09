import Foundation
import Testing
@testable import GuardDogKit

/// The figures the DNS page and Settings ▸ DNS show, worked out on a clock the tests move: each chosen server's, the
/// servers asked unencrypted, and the whole.
struct DNSMetricsTests {
    typealias F = RuleFixtures
    let t0 = RuleFixtures.t0
    let clock = TestClock()
    let servers = [DNSServer(name: "A", transport: .https, url: URL(string: "https://dns.example.net/dns-query")),
                   DNSServer(name: "B", transport: .tls, host: "dot.example.org")]
    let connection = DNSConnectionDetails(local: "192.168.1.20:52114", remote: "192.0.2.1:443", connectedAt: RuleFixtures.t0,
                                          httpVersion: "HTTP/2", tlsVersion: "TLS 1.3")

    func activity() -> DNSActivity {
        let clock = clock
        return DNSActivity(clock: { clock.now })
    }

    func entry(_ name: String, _ outcome: DNSOutcome = .answered(["192.0.2.1"]), milliseconds: Double? = 20) -> DNSLogEntry {
        DNSLogEntry(date: clock.now, app: F.safari, name: name, type: "A", outcome: outcome, answeredBy: "A · HTTPS", encrypted: true,
                    milliseconds: milliseconds, responseCode: outcome.isFailure || outcome.isBlocked ? nil : 0)
    }

    @Test("a server's rates: answered of asked, and lookups sent on a connection already open of all sent; none before the first")
    func serverRates() {
        var pool = ResolverPool(count: 2)
        #expect(pool.health[0].successRate == nil && pool.health[0].reuseRate == nil && pool.health[0].lookups == 0)
        pool.sent(0, reused: false, connection: connection)
        pool.succeeded(0, milliseconds: 30, at: t0)
        pool.sent(0, reused: true, connection: nil)
        pool.succeeded(0, milliseconds: 10, at: t0 + 1)
        pool.sent(0, reused: true, connection: nil)
        pool.failed(0, reason: "The server didn’t answer in time.", at: t0 + 2)
        pool.sent(0, reused: true, connection: nil)
        pool.succeeded(0, milliseconds: 20, at: t0 + 3)
        let health = pool.health[0]
        #expect(health.lookups == 4 && health.successRate == 0.75)
        #expect(health.reusedConnections == 3 && health.newConnections == 1 && health.reuseRate == 0.75)
        #expect(health.connection == connection, "a lookup on the open connection keeps what's known of it")
        #expect(health.lastLookupAt == t0 + 3 && health.consecutiveFailures == 0)
        #expect(health.lastFailure == "The server didn’t answer in time." && health.lastFailureAt == t0 + 2)
        // A new connection replaces what was known.
        var later = connection
        later.connectedAt = t0 + 100
        later.httpVersion = "HTTP/3"
        pool.sent(0, reused: false, connection: later)
        #expect(pool.health[0].connection == later && pool.health[0].reuseRate == 3.0 / 5)
        // Servers that aren't there are ignored.
        pool.sent(7, reused: false, connection: connection)
        #expect(pool.health[1] == DNSServerHealth())
    }

    @Test("a server's status: not asked yet, answering, failing after a failure, set aside after three in a row; answering again with an answer")
    func serverStatus() {
        var pool = ResolverPool(count: 2)
        #expect(pool.health[0].status(at: t0) == .unused)
        pool.succeeded(0, milliseconds: 10, at: t0)
        #expect(pool.health[0].status(at: t0) == .answering)
        pool.failed(0, reason: "x", at: t0 + 1)
        #expect(pool.health[0].status(at: t0 + 1) == .failing)
        pool.failed(0, reason: "x", at: t0 + 2)
        pool.failed(0, reason: "x", at: t0 + 3)
        #expect(pool.health[0].status(at: t0 + 3) == .setAside)
        #expect(pool.health[0].status(at: t0 + 63) == .failing, "back after a minute, its last lookup still failed")
        pool.succeeded(0, milliseconds: 10, at: t0 + 64)
        #expect(pool.health[0].status(at: t0 + 64) == .answering)
        #expect([DNSServerStatus.unused, .answering, .failing, .setAside].map(\.title) == ["Not asked yet", "Answering", "Failing", "Set aside"])
    }

    @Test("the whole: answered of all lookups (a blocked one is answered, by GuardDog), the second server's share of the chosen servers' answers, the average time of answered lookups, the last lookup")
    func overall() {
        let activity = activity()
        activity.setRunning(true)
        activity.setServers(servers)
        var report = activity.report()
        #expect(report.successRate == nil && report.secondaryShare == nil && report.answeredMilliseconds == nil && report.lastLookupAt == nil)
        activity.record(entry("a.example.com", milliseconds: 10), answeredBy: 0)
        activity.record(entry("b.example.com", milliseconds: 30), answeredBy: 0)
        activity.record(entry("c.example.com", milliseconds: 50), answeredBy: 1)
        activity.record(entry("d.example.com", milliseconds: 70), answeredBy: 0)
        clock.advance(5)
        activity.record(entry("ads.example.net", .blocked("example.net"), milliseconds: 0.1))
        activity.record(entry("e.example.com", .failed("The server didn’t answer in time."), milliseconds: 4_000))
        activity.record(entry("printer.local", milliseconds: 4))
        activity.record(entry("f.example.com", milliseconds: 1), answeredBy: 9)
        report = activity.report()
        #expect(report.lookups == 8 && report.failed == 1 && report.successRate == 7.0 / 8)
        #expect(report.chosenAnswers == 4 && report.secondaryAnswers == 1 && report.secondaryShare == 0.25, "a server that isn't there is let go")
        #expect(report.answeredMilliseconds == (10 + 30 + 50 + 70 + 4 + 1) / 6.0, "blocked and failed lookups left out")
        #expect(report.lastLookupAt == t0 + 5)
        // With one server there's no second to share; new servers start over.
        activity.setServers([servers[0]])
        #expect(activity.report().secondaryShare == nil && activity.report().chosenAnswers == 0)
        activity.setServers(servers)
        activity.record(entry("g.example.com"), answeredBy: 1)
        #expect(activity.report().secondaryShare == 1)
        // The share of answers, with none: nil, not zero.
        #expect(DNSStatusReport(state: .active, isRunning: true, servers: servers.map { .init(server: $0, health: DNSServerHealth()) })
            .secondaryShare == nil)
    }

    @Test("connections are noted by server, not by number: a note about servers no longer used is let go; a server's password doesn't keep it from being found, and reports carry none")
    func connectionNotes() {
        let activity = activity()
        var signedIn = servers[0]
        signedIn.username = "me"
        signedIn.password = "secret"
        activity.setServers([signedIn, servers[1]])
        activity.sent(to: signedIn, reused: false, connection: connection)
        activity.sent(to: signedIn, reused: true, connection: nil)
        activity.sent(to: DNSServer(name: "Gone", transport: .tls, host: "gone.example.net"), reused: false, connection: connection)
        let report = activity.report()
        #expect(report.servers[0].health.connection == connection && report.servers[0].health.reuseRate == 0.5)
        #expect(report.servers[1].health.connection == nil && report.servers[1].health.reuseRate == nil)
        #expect(report.servers[0].server.password == nil && report.servers[0].server.passwordWithheld)
        #expect(!XPCCodec.encode(report).contains(Data("secret".utf8)))
        // The same server with another password is the same server: its figures stay.
        signedIn.password = "changed"
        activity.setServers([signedIn, servers[1]])
        #expect(activity.report().servers[0].health.newConnections == 1)
    }

    @Test("the servers asked unencrypted: each by its role and address, with figures of its own, the most recently used first; let go after an hour unused, or beyond eight")
    func plainServers() {
        let activity = activity()
        let plainConnection = DNSConnectionDetails(local: "192.168.1.20:53001", remote: "192.168.1.1:53", connectedAt: t0)
        activity.plainLookup("192.168.1.1", role: .network, milliseconds: 4, failure: nil, connection: plainConnection)
        clock.advance(1)
        activity.plainLookup("192.168.1.53", role: .exception, milliseconds: 6, failure: nil, connection: nil)
        clock.advance(1)
        activity.plainLookup("192.168.1.1", role: .network, milliseconds: nil, failure: "The server didn’t answer in time.", connection: nil)
        var plain = activity.report().plainServers
        #expect(plain.map(\.title) == ["Network’s DNS · 192.168.1.1", "Exception’s server · 192.168.1.53"])
        let network = plain[0].health
        #expect(network.lookups == 2 && network.successRate == 0.5 && network.consecutiveFailures == 1)
        #expect(network.lastFailure == "The server didn’t answer in time." && network.lastFailureAt == t0 + 2 && network.lastLookupAt == t0 + 2)
        #expect(network.reuseRate == 0, "each lookup goes on a connection of its own")
        #expect(network.connection == plainConnection && network.averageMilliseconds == 4)
        #expect(plain[0].health.status(at: clock.now) == .failing && plain[1].health.status(at: clock.now) == .answering)
        // The same address in another role is listed apart.
        activity.plainLookup("192.168.1.1", role: .vpn, milliseconds: 8, failure: nil, connection: nil)
        #expect(activity.report().plainServers.map(\.id) == ["network 192.168.1.1", "vpn 192.168.1.1", "exception 192.168.1.53"],
                "as recent: by role")
        clock.advance(3_601)
        #expect(activity.report().plainServers.isEmpty, "an hour without a lookup")
        for index in 0..<10 {
            clock.advance(1)
            activity.plainLookup("10.0.0.\(index)", role: .vpn, milliseconds: 9, failure: nil, connection: nil)
        }
        plain = activity.report().plainServers
        #expect(plain.count == DNSActivity.plainLimit && plain.first?.address == "10.0.0.9" && plain.last?.address == "10.0.0.2")
    }

    @Test("a route's reason says which unencrypted servers it went to: a VPN's, an exception's own, or the network's")
    func plainRoles() {
        typealias Role = DNSStatusReport.PlainServer.Role
        #expect(Role(.splitDNS) == .vpn && Role(.exceptionServer) == .exception)
        for reason in [DNSRouteReason.networkServers, .localName, .exception, .serverName, .unreachable, .unencryptedProfile] {
            #expect(Role(reason) == .network, "\(reason)")
        }
        #expect([Role.network, .vpn, .exception].map(\.title) == ["Network’s DNS", "VPN’s DNS", "Exception’s server"])
    }

    @Test("a connection's ends are written as addresses are: IPv6 in brackets; HTTP and TLS versions as people know them")
    func connectionText() {
        #expect(DNSConnectionDetails.endpoint("9.9.9.9", port: 443) == "9.9.9.9:443")
        #expect(DNSConnectionDetails.endpoint("2620:fe::fe", port: 853) == "[2620:fe::fe]:853")
        #expect(DNSConnectionDetails.httpVersion("h2") == "HTTP/2" && DNSConnectionDetails.httpVersion("h3") == "HTTP/3")
        #expect(DNSConnectionDetails.httpVersion("http/1.1") == "HTTP/1.1" && DNSConnectionDetails.httpVersion("") == nil)
        #expect(DNSConnectionDetails.httpVersion(nil) == nil && DNSConnectionDetails.httpVersion("spdy/3") == "SPDY/3")
        // The numbers TLS gives its versions, as Security's tls_protocol_version_t has them.
        #expect([0x0301, 0x0302, 0x0303, 0x0304].map { DNSConnectionDetails.tlsVersion($0) } == ["TLS 1.0", "TLS 1.1", "TLS 1.2", "TLS 1.3"])
        #expect(DNSConnectionDetails.tlsVersion(0xFEFD) == "DTLS 1.2" && DNSConnectionDetails.tlsVersion(0) == nil)
    }

    @Test("the report goes to the app whole, through the filter's messages")
    func coding() throws {
        let activity = SampleTraffic.dnsActivity(settings: SampleTraffic.dnsSettings, now: t0, blocked: SampleDNSTests.blocked)
        let report = activity.report()
        #expect(try XPCCodec.decode(FilterResponse.self, from: XPCCodec.encode(FilterResponse.dnsStatus(report))) == .dnsStatus(report))
        let entries = activity.entries(DNSLogQuery(limit: 10_000))
        #expect(try XPCCodec.decode(FilterResponse.self, from: XPCCodec.encode(FilterResponse.dnsLog(entries))) == .dnsLog(entries))
    }
}

/// The DNS log: each lookup's status and message, who answered, and what Clear and Errors leave out.
struct DNSLogTests {
    typealias F = RuleFixtures
    let clock = TestClock()

    func entry(_ outcome: DNSOutcome, name: String = "www.example.com", code: UInt8?, type: String = "A", answeredBy: String = "Quad9 · HTTPS",
               server: String? = nil) -> DNSLogEntry {
        DNSLogEntry(date: clock.now, app: F.safari, name: name, type: type, outcome: outcome, answeredBy: answeredBy, encrypted: server == nil,
                    milliseconds: 20, responseCode: code, server: server)
    }

    @Test("a lookup's status and message: its addresses, no such domain, a blocklist's entry, the server's error, or why no one answered")
    func statusAndMessage() {
        let found = entry(.answered(["192.0.2.1", "2001:db8::1"]), code: 0)
        #expect(found.status == .answered && found.message == "192.0.2.1, 2001:db8::1")
        #expect(entry(.answered([]), code: 0).message == "No addresses")
        #expect(entry(.answered([]), code: 0, type: "HTTPS").message == "Answered")
        let servfail = entry(.answered([]), code: 2)
        #expect(servfail.status == .serverError && servfail.message == "The server couldn’t find an answer (SERVFAIL).")
        #expect(entry(.answered([]), code: 5).message == "The server refused to answer (REFUSED).")
        #expect(entry(.answered([]), code: 9).message == "The server answered with an error (NOTAUTH).")
        #expect(entry(.answered(["192.0.2.1"]), code: nil).status == .answered, "no code kept: as it came")
        let missing = entry(.noSuchName, code: 3)
        #expect(missing.status == .noSuchName && missing.message == "The domain doesn’t exist.")
        let blocked = entry(.blocked("example.net"), code: nil)
        #expect(blocked.status == .blocked && blocked.message == "On a blocklist: example.net")
        let failed = entry(.failed("The server didn’t answer in time."), code: nil)
        #expect(failed.status == .failed && failed.message == "The server didn’t answer in time.")
        #expect(DNSLookupStatus.allCases.filter(\.isError) == [.serverError, .failed])
        #expect(DNSLookupStatus.allCases.map(\.title) == ["Answered", "No such domain", "Blocked", "Server error", "Failed"])
    }

    @Test("who answered: a chosen server by its title; an unencrypted one with its address, once")
    func answeredBy() {
        #expect(entry(.answered([]), code: 0).answeredByTitle == "Quad9 · HTTPS")
        let exception = entry(.answered([]), code: 0, answeredBy: DNSRouteReason.exceptionServer.title, server: "192.168.1.53")
        #expect(exception.answeredByTitle == "Exception’s server · 192.168.1.53" && !exception.encrypted)
        #expect(entry(.answered([]), code: 0, answeredBy: "Router 192.168.1.1", server: "192.168.1.1").answeredByTitle == "Router 192.168.1.1")
    }

    @Test("Clear: lookups logged until then are left out, later ones shown; the counts go on")
    func cleared() {
        let activity = DNSActivity(clock: { [clock] in clock.now })
        activity.record(entry(.answered([]), name: "a.example.com", code: 0))
        clock.advance(1)
        let cleared = clock.now
        activity.record(entry(.answered([]), name: "b.example.com", code: 0))
        clock.advance(1)
        activity.record(entry(.answered([]), name: "c.example.com", code: 0))
        #expect(activity.entries(DNSLogQuery(after: cleared)).map(\.name) == ["c.example.com"])
        #expect(activity.entries(DNSLogQuery(show: .errors, after: cleared)).isEmpty)
        #expect(activity.entries(DNSLogQuery()).count == 3 && activity.report().lookups == 3)
    }

    @Test("entries logged before codes and servers were kept still read")
    func olderEntries() throws {
        let json = #"{"id": "D0D0D0D0-0000-4000-8000-000000000001", "date": 0, "name": "example.com", "type": "A", "#
            + #""outcome": {"answered": {"_0": ["192.0.2.1"]}}, "answeredBy": "Quad9 · HTTPS", "encrypted": true, "milliseconds": 20}"#
        let entry = try JSONDecoder().decode(DNSLogEntry.self, from: Data(json.utf8))
        #expect(entry.responseCode == nil && entry.server == nil && entry.status == .answered && entry.message == "192.0.2.1")
    }
}
