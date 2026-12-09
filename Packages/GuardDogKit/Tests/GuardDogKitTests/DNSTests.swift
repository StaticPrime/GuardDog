import Foundation
import Testing
@testable import GuardDogKit

/// DNS messages built by hand, as servers and resolvers send them.
enum DNSBytes {
    static func u16(_ value: UInt16) -> [UInt8] { [UInt8(value >> 8), UInt8(value & 0xFF)] }

    static func name(_ name: String) -> [UInt8] {
        name.split(separator: ".").flatMap { [UInt8($0.utf8.count)] + Array($0.utf8) } + [0]
    }

    static let v6: [UInt8] = [0x20, 0x01, 0x0D, 0xB8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x07]

    /// An answer to "www.example.com" (A): an alias to edge.example.com, its target written as "edge" and a pointer to
    /// the question's "example.com"; then edge.example.com's A and AAAA records, their owners pointers to the alias's
    /// target.
    static func answer(id: UInt16 = 0x4242, flags: UInt8 = 0x81, code: DNSResponseCode = .noError, ttl: UInt32 = 300) -> [UInt8] {
        var bytes = u16(id) + [flags, 0x80 | code.rawValue] + u16(1) + u16(3) + u16(0) + u16(0)
        // The question, at 12: "www" at 12, "example" at 16.
        bytes += name("www.example.com") + u16(DNSRecordType.a) + u16(1)
        let cname = bytes.count
        let target: [UInt8] = [4] + Array("edge".utf8) + [0xC0, 16]
        bytes += [0xC0, 12] + u16(DNSRecordType.cname) + u16(1) + NamesTests.u32(ttl) + u16(UInt16(target.count)) + target
        let targetOffset = UInt8(cname + 12)
        bytes += [0xC0, targetOffset] + u16(DNSRecordType.a) + u16(1) + NamesTests.u32(ttl) + u16(4) + [192, 0, 2, 7]
        bytes += [0xC0, targetOffset] + u16(DNSRecordType.aaaa) + u16(1) + NamesTests.u32(ttl) + u16(16) + v6
        return bytes
    }

    static let answers = [DNSMessage.Answer(name: "www.example.com", address: "192.0.2.7", ttl: 300),
                          DNSMessage.Answer(name: "www.example.com", address: "2001:db8::7", ttl: 300)]
}

// MARK: - The wire

/// Reading lookups, making answers, and changing message IDs.
struct DNSWireTests {
    @Test("a query made here reads back: its name, type, ID and recursion wanted")
    func queryRoundTrip() throws {
        let data = DNSQuery.make(name: "WWW.Example.COM.", type: DNSRecordType.aaaa, id: 0xBEEF)
        let query = try #require(DNSQuery(data))
        #expect(query.name == "www.example.com" && query.type == DNSRecordType.aaaa && query.typeName == "AAAA")
        #expect(query.id == 0xBEEF && query.recordClass == 1 && query.recursionDesired)
        #expect(query.raw == data)
        #expect(DNSQuery(DNSQuery.make(name: "example.net", id: 1))?.type == DNSRecordType.a)
        #expect(DNSRecordType.name(65) == "HTTPS" && DNSRecordType.name(99) == "TYPE99")
    }

    @Test("only a standard query with one question is read: catches answering a response, a status request or a batch")
    func queryRejects() {
        let good = [UInt8](DNSQuery.make(name: "www.example.com", id: 7))
        var response = good
        response[2] |= 0x80
        #expect(DNSQuery(Data(response)) == nil, "a response")
        var status = good
        status[2] |= 2 << 3
        #expect(DNSQuery(Data(status)) == nil, "opcode 2, a status request")
        var notify = good
        notify[2] |= 4 << 3
        #expect(DNSQuery(Data(notify)) == nil, "opcode 4, a notify")
        var none = good
        none[5] = 0
        #expect(DNSQuery(Data(none)) == nil, "no question")
        var two = good + DNSBytes.name("example.org") + [0, 1, 0, 1]
        two[5] = 2
        #expect(DNSQuery(Data(two)) == nil, "two questions")
        #expect(DNSQuery(Data(good)) != nil)
    }

    @Test("cut-short and made-up bytes are read as nothing: catches reading past the end")
    func queryGarbage() {
        let good = [UInt8](DNSQuery.make(name: "www.example.com", id: 7))
        for length in [0, 1, 11, 12, 13, 20, good.count - 4, good.count - 1] {
            #expect(DNSQuery(Data(good.prefix(length))) == nil, "\(length) bytes")
        }
        #expect(DNSQuery(Data("GET / HTTP/1.1\r\nHost: example.com\r\n\r\n".utf8)) == nil)
        var longLabel = Array(good.prefix(12))
        longLabel += [64] + [UInt8](repeating: 0x61, count: 64) + [0, 0, 1, 0, 1]
        #expect(DNSQuery(Data(longLabel)) == nil, "a label can't be longer than 63")
        var longName = Array(good.prefix(12))
        for _ in 0..<5 { longName += [60] + [UInt8](repeating: 0x61, count: 60) }
        longName += [0, 0, 1, 0, 1]
        #expect(DNSQuery(Data(longName)) == nil, "a name can't be longer than 255")
        #expect(DNSQuery(Data(good + [UInt8](repeating: 0, count: 65_536 - good.count))) == nil, "more than a message holds")
    }

    @Test("a pointer loop in the question is read as nothing", .timeLimit(.minutes(1)))
    func queryPointerLoop() {
        let looping: [UInt8] = [0, 9, 0x01, 0x00, 0, 1, 0, 0, 0, 0, 0, 0, 0xC0, 12, 0, 1, 0, 1]
        #expect(DNSQuery(Data(looping)) == nil)
        let pingPong: [UInt8] = [0, 9, 0x01, 0x00, 0, 1, 0, 0, 0, 0, 0, 0, 0xC0, 14, 0xC0, 12, 0, 1, 0, 1]
        #expect(DNSQuery(Data(pingPong)) == nil)
    }

    @Test("a made-up answer keeps the lookup's ID and question, and says it's a response with its code")
    func reply() throws {
        let query = try #require(DNSQuery(DNSQuery.make(name: "ads.example.net", type: DNSRecordType.aaaa, id: 0xBEEF)))
        for code in [DNSResponseCode.nameError, .serverFailure, .refused] {
            let reply = [UInt8](query.reply(code))
            #expect(reply.count == query.raw.count)
            #expect(reply[0] == 0xBE && reply[1] == 0xEF)
            #expect(reply[2] & 0x80 != 0, "QR")
            #expect(reply[2] & 0x78 == 0, "opcode 0")
            #expect(reply[2] & 0x01 != 0, "recursion desired, as asked")
            #expect(reply[3] == 0x80 | code.rawValue, "recursion available, and the code")
            #expect(Array(reply[4..<12]) == [0, 1, 0, 0, 0, 0, 0, 0])
            #expect(Array(reply[12...]) == Array(query.raw[12...]), "the question as asked")
            let summary = try #require(DNSAnswerSummary(Data(reply)))
            #expect(summary.id == 0xBEEF && summary.code == code && !summary.truncated && summary.addresses.isEmpty)
            #expect(DNSMessage(Data(reply))?.questions == ["ads.example.net"])
            #expect(DNSQuery(Data(reply)) == nil, "an answer isn't a lookup")
        }
    }

    @Test("a made-up answer leaves out what followed the question, and the flags an answer can't have: catches an OPT record counted but cut off")
    func replyDropsExtras() throws {
        var bytes = [UInt8](DNSQuery.make(name: "www.example.com", id: 0x0102))
        let questionEnd = bytes.count
        // An EDNS OPT record in the additional section, the way resolvers send one.
        bytes[11] = 1
        bytes += [0] + DNSBytes.u16(DNSRecordType.opt) + DNSBytes.u16(1232) + [0, 0, 0, 0] + DNSBytes.u16(0)
        // Recursion not wanted; authoritative and truncated set, though a lookup wouldn't.
        bytes[2] = 0x06
        let query = try #require(DNSQuery(Data(bytes)))
        #expect(!query.recursionDesired)
        let reply = [UInt8](query.reply(.nameError))
        #expect(reply.count == questionEnd)
        #expect(reply[2] == 0x80, "QR only: no AA, TC or RD")
        #expect(reply[10] == 0 && reply[11] == 0)
        #expect(DNSMessage(Data(reply)) != nil)
    }

    @Test("an answer's addresses are summed up, through its alias and its compressed names")
    func answerSummary() throws {
        let summary = try #require(DNSAnswerSummary(Data(DNSBytes.answer())))
        #expect(summary.id == 0x4242 && summary.code == .noError && !summary.truncated)
        #expect(summary.addresses == DNSBytes.answers)
        var truncated = DNSBytes.answer(code: .serverFailure)
        truncated[2] |= 0x02
        let cut = try #require(DNSAnswerSummary(Data(truncated)))
        #expect(cut.truncated && cut.code == .serverFailure)
        var odd = DNSBytes.answer()
        odd[3] = 0x8B
        #expect(DNSAnswerSummary(Data(odd))?.code == nil, "a code it doesn't know")
        #expect(DNSAnswerSummary(DNSQuery.make(name: "www.example.com", id: 1)) == nil, "a lookup isn't an answer")
        #expect(DNSAnswerSummary(Data([0x81, 0x80])) == nil)
    }

    @Test("an answer whose names point in a loop gives no addresses, and doesn't hang", .timeLimit(.minutes(1)))
    func answerPointerLoop() throws {
        var looping = DNSBytes.u16(9) + [0x81, 0x80] + DNSBytes.u16(1) + DNSBytes.u16(1) + DNSBytes.u16(0) + DNSBytes.u16(0)
        looping += DNSBytes.name("www.example.com") + [0, 1, 0, 1]
        let owner = UInt8(looping.count)
        looping += [0xC0, owner] + [0, 1, 0, 1] + NamesTests.u32(60) + [0, 4, 192, 0, 2, 1]
        let summary = try #require(DNSAnswerSummary(Data(looping)))
        #expect(summary.id == 9 && summary.addresses.isEmpty)
        // An alias whose target points at itself: the record is skipped, the address still read.
        var alias = DNSBytes.u16(9) + [0x81, 0x80] + DNSBytes.u16(1) + DNSBytes.u16(2) + DNSBytes.u16(0) + DNSBytes.u16(0)
        alias += DNSBytes.name("www.example.com") + [0, 1, 0, 1]
        let data = UInt8(alias.count + 12)
        alias += [0xC0, 12, 0, 5, 0, 1] + NamesTests.u32(60) + [0, 2, 0xC0, data]
        alias += [0xC0, 12, 0, 1, 0, 1] + NamesTests.u32(60) + [0, 4, 192, 0, 2, 1]
        #expect(DNSAnswerSummary(Data(alias))?.addresses.map(\.address) == ["192.0.2.1"])
    }

    @Test("a message's ID is read and changed in place, in a slice too: catches indexing a slice from 0")
    func messageID() {
        let data = Data([0x12, 0x34, 0xAA, 0xBB])
        #expect(DNSMessageID.read(data) == 0x1234)
        #expect(DNSMessageID.replacing(0xABCD, in: data) == Data([0xAB, 0xCD, 0xAA, 0xBB]))
        #expect(data == Data([0x12, 0x34, 0xAA, 0xBB]), "the original is left alone")
        let slice = Data([0, 4, 0x12, 0x34, 0xAA, 0xBB]).dropFirst(2)
        #expect(DNSMessageID.read(slice) == 0x1234)
        #expect(DNSMessageID.replacing(0, in: slice) == Data([0, 0, 0xAA, 0xBB]))
        #expect(DNSMessageID.read(Data([1])) == nil && DNSMessageID.replacing(5, in: Data([1])) == Data([1]))
    }
}

// MARK: - Routing

/// Where each lookup goes: the network's servers, a VPN's, the chosen ones, or nowhere.
struct DNSRoutingTests {
    let network = SystemResolver(servers: ["192.168.1.1"])
    let settings = DNSSettings(isOn: true,
                               servers: [DNSServer(name: "Example DoH", transport: .https, url: URL(string: "https://DNS.Example.net/dns-query")),
                                         DNSServer(name: "Example DoT", transport: .tls, host: "dot.example.org")],
                               exceptions: ["fritz.box", "*.Corp.Example.com.", " "])

    func route(_ name: String, _ settings: DNSSettings? = nil, system: [SystemResolver]? = nil, profile: UUID? = nil) -> DNSRoute {
        DNSRouting.route(name, settings: settings ?? self.settings, system: system ?? [network], profile: profile)
    }

    @Test("local names stay on the network: single labels, .local, home.arpa, and private addresses' reverse lookups")
    func localNames() {
        for name in ["printer", "Printer.Local.", "mac-mini.local", "router.home.arpa", "home.arpa", "nas.lan", "localhost", "captive.apple.com",
                     "4.3.2.10.in-addr.arpa", "1.1.168.192.in-addr.arpa", "9.9.16.172.in-addr.arpa", "9.9.31.172.in-addr.arpa",
                     "1.0.254.169.in-addr.arpa", "1.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.d.f.ip6.arpa", "x.9.e.f.ip6.arpa"] {
            #expect(route(name) == .network(["192.168.1.1"], .localName), "\(name)")
        }
    }

    @Test("names that only look local go to the chosen servers: catches public reverse lookups and look-alikes leaking out unencrypted")
    func notLocal() {
        for name in ["www.example.com", "local.example.com", "example.local.net", "notlocal", "9.9.9.9.in-addr.arpa", "1.1.15.172.in-addr.arpa",
                     "1.1.32.172.in-addr.arpa", "1.1.168.193.in-addr.arpa", "x.0.e.f.ip6.arpa", "x.8.d.2.ip6.arpa"] {
            #expect(route(name) == (name.contains(".") ? .chosen : .network(["192.168.1.1"], .localName)), "\(name)")
        }
    }

    @Test("an exception covers its domain and every name under it, however it's written")
    func exceptions() {
        #expect(route("fritz.box") == .network(["192.168.1.1"], .exception))
        #expect(route("WWW.Fritz.Box.") == .network(["192.168.1.1"], .exception))
        #expect(route("a.b.corp.example.com") == .network(["192.168.1.1"], .exception))
        #expect(route("notfritz.box") == .chosen)
        #expect(route("example.com") == .chosen, "a blank exception covers nothing")
    }

    @Test("a VPN's domains go to its servers, the longest match winning whatever the order, and before anything else")
    func splitDNS() {
        let vpn = SystemResolver(servers: ["10.0.0.53"], matchDomains: ["Corp.Example.com.", "example.com"])
        let office = SystemResolver(servers: ["10.9.0.53"], matchDomains: ["eu.corp.example.com"])
        let empty = SystemResolver(servers: [], matchDomains: ["www.example.org"])
        for system in [[network, vpn, office, empty], [office, empty, network, vpn]] {
            #expect(route("wiki.corp.example.com", system: system) == .network(["10.0.0.53"], .splitDNS))
            #expect(route("x.eu.corp.example.com", system: system) == .network(["10.9.0.53"], .splitDNS))
            #expect(route("www.example.com", system: system) == .network(["10.0.0.53"], .splitDNS))
            #expect(route("www.example.org", system: system) == .chosen, "a resolver with no servers is passed over")
            #expect(route("notexample.com", system: system) == .chosen)
            // Before the exceptions, and with no servers chosen.
            #expect(route("a.corp.example.com", system: system) == .network(["10.0.0.53"], .splitDNS))
            #expect(route("www.example.com", DNSSettings(), system: system) == .network(["10.0.0.53"], .splitDNS))
            #expect(route("www.example.net", DNSSettings(), system: system) == .network(["192.168.1.1"], .networkServers))
        }
    }

    @Test("a chosen server's own name is looked up through the network, so it can be reached: only that name")
    func bootstrap() {
        #expect(route("dns.example.net") == .network(["192.168.1.1"], .serverName))
        #expect(route("DOT.Example.org.") == .network(["192.168.1.1"], .serverName))
        #expect(route("www.dns.example.net") == .chosen)
        #expect(route("example.net") == .chosen)
        let plain = DNSSettings(servers: [DNSServer(name: "Router", transport: .plain, addresses: ["192.0.2.53"])])
        #expect(route("192.0.2.53", plain) == .chosen, "a server given by address has no name to look up")
    }

    @Test("with no servers chosen lookups go to the network's; with no network servers, where it'd send them, nowhere")
    func noServers() {
        #expect(route("www.example.com", DNSSettings()) == .network(["192.168.1.1"], .networkServers))
        #expect(route("printer.local", DNSSettings()) == .network(["192.168.1.1"], .networkServers))
        let vpnOnly = [SystemResolver(servers: ["10.0.0.53"], matchDomains: ["corp.example.com"])]
        for system in [[], vpnOnly, [SystemResolver(servers: [])]] {
            #expect(route("www.example.com", DNSSettings(), system: system) == .nowhere)
            #expect(route("www.example.com", system: system) == .chosen, "the chosen servers don't need the network's")
            #expect(route("printer.local", system: system) == .nowhere)
            #expect(route("fritz.box", system: system) == .nowhere)
            #expect(route("dns.example.net", system: system) == .nowhere)
        }
        #expect(route("x.corp.example.com", DNSSettings(), system: vpnOnly) == .network(["10.0.0.53"], .splitDNS))
    }

    @Test("an exception with a server of its own sends its domain there, unencrypted, with no servers chosen or none of the network's; the longest exception wins")
    func exceptionServers() {
        var settings = self.settings
        settings.exceptions = [DNSException(domain: "corp.example.com", server: "192.0.2.53"),
                               DNSException(domain: "EU.Corp.Example.com.", server: " 2001:db8::53 "),
                               "lab.corp.example.com",
                               DNSException(domain: "bad.example.com", server: "dns.example.com")]
        #expect(route("wiki.corp.example.com", settings) == .network(["192.0.2.53"], .exceptionServer))
        #expect(route("corp.example.com", settings) == .network(["192.0.2.53"], .exceptionServer))
        #expect(route("x.eu.corp.example.com", settings) == .network(["2001:db8::53"], .exceptionServer))
        #expect(route("x.lab.corp.example.com", settings) == .network(["192.168.1.1"], .exception), "the longer exception, to the network's servers")
        #expect(route("www.bad.example.com", settings) == .network(["192.168.1.1"], .exception), "a server that isn't an address: the network's")
        #expect(route("www.example.com", settings) == .chosen)
        #expect(route("wiki.corp.example.com", settings, system: []) == .network(["192.0.2.53"], .exceptionServer), "with no network servers")
        var noServers = settings
        noServers.servers = []
        #expect(route("wiki.corp.example.com", noServers) == .network(["192.0.2.53"], .exceptionServer), "with no servers chosen")
        #expect(route("x.lab.corp.example.com", noServers) == .network(["192.168.1.1"], .networkServers))
    }

    @Test("an exception's server and a VPN's domain: the longer domain wins; as long, the exception, which the person set")
    func exceptionServersAndVPNs() {
        var settings = self.settings
        settings.exceptions = [DNSException(domain: "corp.example.com", server: "192.0.2.53")]
        let vpn = SystemResolver(servers: ["10.0.0.53"], matchDomains: ["corp.example.com"])
        let office = SystemResolver(servers: ["10.9.0.53"], matchDomains: ["eu.corp.example.com"])
        #expect(route("wiki.corp.example.com", settings, system: [network, vpn]) == .network(["192.0.2.53"], .exceptionServer))
        #expect(route("x.eu.corp.example.com", settings, system: [network, vpn, office]) == .network(["10.9.0.53"], .splitDNS))
        settings.exceptions.append("wiki.corp.example.com")
        #expect(route("wiki.corp.example.com", settings, system: [network, vpn]) == .network(["10.0.0.53"], .splitDNS),
                "an exception to the network's servers leaves a VPN's domain to the VPN")
    }

    @Test("an exception for one profile applies only while that profile is on; the others in every profile, and with none on")
    func exceptionProfiles() {
        let office = UUID(), cafe = UUID()
        var settings = self.settings
        settings.exceptions = [DNSException(domain: "corp.example.com", server: "192.0.2.53", profileID: office),
                               DNSException(domain: "hotspot.example.net", profileID: cafe), "fritz.box"]
        #expect(route("wiki.corp.example.com", settings, profile: office) == .network(["192.0.2.53"], .exceptionServer))
        #expect(route("wiki.corp.example.com", settings, profile: cafe) == .chosen)
        #expect(route("wiki.corp.example.com", settings) == .chosen, "with no profile on")
        #expect(route("hotspot.example.net", settings, profile: cafe) == .network(["192.168.1.1"], .exception))
        #expect(route("hotspot.example.net", settings, profile: office) == .chosen)
        for profile in [office, cafe, nil] {
            #expect(route("fritz.box", settings, profile: profile) == .network(["192.168.1.1"], .exception))
        }
        #expect(settings.exceptions[0].applies(in: office) && !settings.exceptions[0].applies(in: nil) && settings.exceptions[2].applies(in: nil))
    }

    @Test("while a profile with encryption off is on, lookups go to the network's servers; exceptions, local names and VPNs as ever; in other profiles, and with none on, encrypted")
    func unencryptedProfiles() {
        let office = UUID(), home = UUID()
        var settings = self.settings
        settings.unencryptedProfiles = [office]
        settings.exceptions = [DNSException(domain: "corp.example.com", server: "192.0.2.53"), "fritz.box"]
        #expect(route("www.example.com", settings, profile: office) == .network(["192.168.1.1"], .unencryptedProfile))
        #expect(route("www.example.com", settings, profile: home) == .chosen)
        #expect(route("www.example.com", settings) == .chosen)
        #expect(route("wiki.corp.example.com", settings, profile: office) == .network(["192.0.2.53"], .exceptionServer))
        #expect(route("printer.local", settings, profile: office) == .network(["192.168.1.1"], .localName))
        #expect(route("fritz.box", settings, profile: office) == .network(["192.168.1.1"], .exception))
        let vpn = SystemResolver(servers: ["10.0.0.53"], matchDomains: ["vpn.example.com"])
        #expect(route("x.vpn.example.com", settings, system: [network, vpn], profile: office) == .network(["10.0.0.53"], .splitDNS))
        #expect(route("www.example.com", settings, system: [], profile: office) == .nowhere, "no network servers to send them to")
        #expect(settings.encrypts(in: home) && settings.encrypts(in: nil) && !settings.encrypts(in: office))
        #expect(DNSRouteReason.unencryptedProfile.title == "Network’s DNS (profile unencrypted)")
        #expect(DNSRouteReason.exceptionServer.title == "Exception’s server")
    }

    @Test("a domain covers itself and the names under it, nothing that merely ends the same way")
    func covers() {
        #expect(DNSRouting.covers("example.com", "example.com"))
        #expect(DNSRouting.covers("example.com", "a.b.example.com"))
        #expect(!DNSRouting.covers("example.com", "notexample.com"))
        #expect(!DNSRouting.covers("example.com", "example.com.evil.net"))
        #expect(!DNSRouting.covers("www.example.com", "example.com"))
    }
}

// MARK: - Settings and the catalog

struct DNSSettingsTests {
    @Test("a server says what's wrong with it: no https address, no plausible name, no IP address")
    func problems() {
        let https = DNSServer(name: "A", transport: .https, url: URL(string: "https://dns.example.net/dns-query"))
        #expect(https.problem == nil)
        for url in [nil, URL(string: "http://dns.example.net/dns-query"), URL(string: "https:///dns-query"), URL(string: "dns.example.net/dns-query"),
                    URL(string: "ftp://dns.example.net/")] {
            var server = https
            server.url = url
            #expect(server.problem == "A DNS-over-HTTPS server needs an https:// address.", "\(String(describing: url))")
        }
        var withBadAddress = https
        withBadAddress.addresses = ["9.9.9.9", "nine"]
        #expect(withBadAddress.problem == "“nine” isn’t an IP address.")

        for transport in [DNSTransport.tls, .quic] {
            #expect(DNSServer(name: "B", transport: transport, host: "dns.example.net", addresses: ["2620:fe::fe"]).problem == nil)
            for host in [nil, "", "dns", "dns..example.net", "-dns.example.net", "dns-.example.net", "dns example.net", "dns.example.net.", "dñs.example.net",
                         String(repeating: "a.", count: 127) + "net"] {
                #expect(DNSServer(name: "B", transport: transport, host: host).problem != nil, "\(String(describing: host))")
            }
        }

        #expect(DNSServer(name: "C", transport: .plain, addresses: ["192.0.2.53", "2001:db8::53"]).problem == nil)
        #expect(DNSServer(name: "C", transport: .plain).problem == "Give an unencrypted server by its IP address.")
        #expect(DNSServer(name: "C", transport: .plain, addresses: ["dns.example.net"]).problem == "Give an unencrypted server by its IP address.")
    }

    @Test("a server's port, the name it goes by, and its title")
    func serverFacts() {
        let https = DNSServer(name: "A", transport: .https, url: URL(string: "https://DNS.Example.net:8443/dns-query"))
        #expect(https.effectivePort == 8443 && https.serverName == "dns.example.net" && https.title == "A · HTTPS")
        var explicit = https
        explicit.port = 9443
        #expect(explicit.effectivePort == 9443)
        #expect(DNSServer(name: "A", transport: .https, url: URL(string: "https://dns.example.net/q")).effectivePort == 443)
        #expect(DNSServer(name: "B", transport: .tls, host: "Dot.Example.org").serverName == "dot.example.org")
        #expect(DNSServer(name: "B", transport: .quic, host: "doq.example.org").effectivePort == 853)
        let plain = DNSServer(name: "C", transport: .plain, addresses: ["192.0.2.53"])
        #expect(plain.effectivePort == 53 && plain.serverName == nil && !DNSTransport.plain.isEncrypted)
    }

    @Test("a plausible server name: two labels or more, of letters, digits and inner hyphens")
    func plausibleNames() {
        for name in ["dns.example.net", "DNS10.Quad9.net", "one.one.one.one", "a-b.example", "1.1.1.1"] { #expect(HostName.isPlausible(name), "\(name)") }
        for name in ["", "localhost", ".example.net", "example..net", "a_b.example.net", "-a.example", "a.example-", String(repeating: "a", count: 64) + ".net"] {
            #expect(!HostName.isPlausible(name), "\(name)")
        }
    }

    @Test("DNS settings read from partial or damaged JSON: what's missing or wrong takes its default")
    func tolerantDecoding() throws {
        let decoder = JSONDecoder()
        #expect(try decoder.decode(DNSSettings.self, from: Data("{}".utf8)) == DNSSettings())
        let partial = try decoder.decode(DNSSettings.self, from: Data(#"{"isOn": true, "exceptions": ["fritz.box"]}"#.utf8))
        #expect(partial == DNSSettings(isOn: true, exceptions: ["fritz.box"]))
        let damaged = try decoder.decode(DNSSettings.self, from: Data(#"{"isOn": "yes", "servers": 5, "whenUnreachable": "sometimes", "blocksListedNames": true}"#.utf8))
        #expect(damaged == DNSSettings(blocksListedNames: true))
        let sample = SampleTraffic.dnsSettings
        #expect(try decoder.decode(DNSSettings.self, from: JSONEncoder().encode(sample)) == sample)
    }

    @Test("filter settings kept before DNS existed still read, with DNS off: catches an upgrade losing every setting")
    func filterSettingsWithoutDNS() throws {
        let old = #"{"mode": "denySilently", "hasChosenMode": true, "fallback": "deny", "filterSwitch": {"on": {}}}"#
        let settings = try JSONDecoder().decode(FilterSettings.self, from: Data(old.utf8))
        #expect(settings.mode == .denySilently && settings.hasChosenMode && settings.fallback == .deny)
        #expect(settings.dns == DNSSettings())
        // The same as an earlier version wrote all of its settings.
        var full = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(FilterSettings(mode: .ask, dns: SampleTraffic.dnsSettings))) as? [String: Any])
        #expect(full["dns"] != nil)
        full["dns"] = nil
        let earlier = try JSONDecoder().decode(FilterSettings.self, from: JSONSerialization.data(withJSONObject: full))
        #expect(earlier == FilterSettings(mode: .ask))
        let withDNS = try JSONDecoder().decode(FilterSettings.self, from: Data(#"{"dns": {"isOn": true}}"#.utf8))
        #expect(withDNS.dns.isOn && withDNS.mode == FilterSettings().mode)
    }

    @Test("exceptions kept as bare domains, as earlier versions did, read as exceptions to the network's servers in every profile, the same each time; one that can't be read is skipped")
    func legacyExceptions() throws {
        let office = UUID()
        let json = #"{"isOn": true, "exceptions": ["fritz.box", {"domain": "corp.example.com", "server": "192.0.2.53", "profileID": ""#
            + office.uuidString + #""}, 5, {"server": "192.0.2.53"}, {"id": "not an id", "domain": "lab.example.com"}]}"#
        let settings = try JSONDecoder().decode(DNSSettings.self, from: Data(json.utf8))
        #expect(settings.exceptions.map(\.domain) == ["fritz.box", "corp.example.com", "lab.example.com"])
        #expect(settings.exceptions[0] == "fritz.box" && settings.exceptions[0].server == nil && settings.exceptions[0].profileID == nil)
        #expect(settings.exceptions[1].server == "192.0.2.53" && settings.exceptions[1].profileID == office)
        #expect(try JSONDecoder().decode(DNSSettings.self, from: Data(json.utf8)) == settings, "the same identifiers each time")
        #expect(try JSONDecoder().decode(DNSSettings.self, from: JSONEncoder().encode(settings)) == settings)
        #expect(DNSException(stringLiteral: "Fritz.Box.").id == DNSException(stringLiteral: "fritz.box").id)
        #expect(DNSException(stringLiteral: "fritz.box").id != DNSException(stringLiteral: "fritz.boxx").id)
        #expect(settings.exceptions.contains("FRITZ.box.") && !settings.exceptions.contains("corp.example.com"),
                "contains: to the network's servers, in every profile")
        var list: [DNSException] = []
        list.append("Corp.Example.com.")
        #expect(list.contains("corp.example.com") && list[0].domain == "corp.example.com")
    }

    @Test("an exception says what's wrong with it: no domain, or a server that isn't an IP address")
    func exceptionProblems() {
        #expect(DNSException(domain: "fritz.box").problem == nil)
        #expect(DNSException(domain: "corp.example.com", server: "192.0.2.53").problem == nil)
        #expect(DNSException(domain: "*.corp.example.com", server: "2001:db8::53").problem == nil)
        for domain in ["", " ", "corp", "corp..example.com"] {
            #expect(DNSException(domain: domain).problem == "Give a domain, such as fritz.box or corp.example.com.", "\(domain)")
        }
        #expect(DNSException(domain: "corp.example.com", server: "dns.example.com").problem == "Give the DNS server by its IP address, such as 192.168.1.53.")
        #expect(DNSException(domain: "corp.example.com", server: " 192.0.2.53 ").hasServer && !DNSException(domain: "corp.example.com").hasServer)
    }

    @Test("a server's password stays in the filter: left out of what clients get, kept when the server comes back as it was, dropped when its address or user name changed, replaced when a new one is typed")
    func passwords() throws {
        let server = DNSServer(name: "Home", transport: .https, url: URL(string: "https://dns.example.net/dns-query"), username: "me", password: "secret")
        let withheld = server.withholdingPassword
        #expect(withheld.password == nil && withheld.passwordWithheld && withheld.hasPassword && withheld.signsIn && withheld.problem == nil)
        #expect(withheld.keepingPassword(from: [server]) == server)
        #expect(server.keepingPassword(from: []) == server, "a password sent along is kept as it is")
        var moved = withheld
        moved.url = URL(string: "https://other.example.net/dns-query")
        #expect(moved.keepingPassword(from: [server]).password == nil && !moved.keepingPassword(from: [server]).passwordWithheld)
        var renamed = withheld
        renamed.username = "you"
        #expect(renamed.keepingPassword(from: [server]).password == nil)
        var retyped = withheld
        retyped.password = "new"
        retyped.passwordWithheld = false
        #expect(retyped.keepingPassword(from: [server]).password == "new")
        var cleared = withheld
        cleared.passwordWithheld = false
        #expect(cleared.keepingPassword(from: [server]).password == nil, "taken out")
        let open = DNSServer(name: "A", transport: .https, url: URL(string: "https://dns.example.net/dns-query"))
        #expect(!open.withholdingPassword.passwordWithheld && !open.hasPassword && !open.signsIn && open.basicAuthorization == nil)
        let json = try #require(String(data: JSONEncoder().encode(withheld), encoding: .utf8))
        #expect(!json.contains("secret") && json.contains("passwordWithheld"))
        #expect(try JSONDecoder().decode(DNSServer.self, from: JSONEncoder().encode(server)) == server, "the filter's own copy keeps it")
    }

    @Test("signing in: HTTP Basic, with a user name, on DNS over HTTPS only")
    func signingIn() {
        let server = DNSServer(name: "Home", transport: .https, url: URL(string: "https://dns.example.net/dns-query"), username: "me", password: "pä ss:1")
        #expect(server.basicAuthorization == "Basic " + Data("me:pä ss:1".utf8).base64EncodedString())
        var noPassword = server
        noPassword.password = nil
        #expect(noPassword.basicAuthorization == "Basic " + Data("me:".utf8).base64EncodedString() && noPassword.problem == nil)
        var colon = server
        colon.username = "me:you"
        #expect(colon.problem == "A user name can’t have a colon in it.")
        var nameless = server
        nameless.username = ""
        #expect(nameless.problem == "Give the user name that goes with the password." && nameless.basicAuthorization == nil)
        let tls = DNSServer(name: "B", transport: .tls, host: "dot.example.net", username: "me")
        #expect(tls.problem == "Only a DNS-over-HTTPS server signs in with a name and password." && tls.basicAuthorization == nil)
    }

    @Test("what the filter sends never carries a password (its settings, a backup, a settings event); what it's sent gets the password back, so unchanged settings aren't a change")
    func passwordsInMessages() throws {
        let server = DNSServer(name: "Home", transport: .https, url: URL(string: "https://dns.example.net/dns-query"), username: "me", password: "secret")
        let settings = FilterSettings(mode: .ask, dns: DNSSettings(isOn: true, servers: [server, SampleTraffic.dnsSettings.servers[1]]))
        let secret = Data("secret".utf8)
        let backup = FilterBackup(created: RuleFixtures.t0, appVersion: "1", rules: [], library: RuleLibrary(), settings: settings)
        for response in [FilterResponse.settings(settings), .backup(backup)] {
            #expect(XPCCodec.encode(response).range(of: secret) != nil)
            #expect(XPCCodec.encode(response.withholdingDNSPasswords).range(of: secret) == nil, "\(response)")
        }
        #expect(XPCCodec.encode(FilterEvent.settings(settings).withholdingDNSPasswords).range(of: secret) == nil)
        #expect(FilterResponse.ok.withholdingDNSPasswords == .ok && FilterEvent.settings(FilterSettings()).withholdingDNSPasswords == .settings(FilterSettings()))

        let sent = settings.withholdingDNSPasswords
        let shown = sent.dns.servers[0]
        #expect(FilterRequest.setSettings(sent).keepingDNSPasswords(from: settings) == .setSettings(settings))
        #expect(AdminLock.changes(from: settings, to: sent.keepingDNSPasswords(from: settings)).isEmpty, "settings sent back unchanged change nothing")
        #expect(FilterRequest.testDNS(shown).keepingDNSPasswords(from: settings) == .testDNS(server))
        #expect(FilterRequest.testDNSName(shown, name: "abc.example.com").keepingDNSPasswords(from: settings) == .testDNSName(server, name: "abc.example.com"))
        let restoring = FilterRequest.restore(backup.withholdingDNSPasswords, authorization: Data([1]))
        #expect(restoring.keepingDNSPasswords(from: settings) == .restore(backup, authorization: Data([1])))
        #expect(FilterRequest.status.keepingDNSPasswords(from: settings) == .status)
    }
}

struct DNSCatalogTests {
    static let catalogURL = TestFiles.repository.appendingPathComponent("GuardDog/Resources/dns-catalog.json")

    @Test("the DNS catalog reads: unique ids, a jurisdiction each, every DoH address https, every way to reach a server sound")
    func catalog() throws {
        let entries = try DNSCatalog.load(from: Self.catalogURL)
        #expect(entries.count >= 6)
        #expect(Set(entries.map(\.id)).count == entries.count)
        for entry in entries {
            #expect(!entry.name.isEmpty && !entry.operator.isEmpty && !entry.description.isEmpty, "\(entry.id)")
            #expect(entry.jurisdiction.code.count == 2 && entry.jurisdiction.code.allSatisfy { $0.isASCII && $0.isUppercase }, "\(entry.id)")
            #expect(!entry.jurisdiction.name.isEmpty, "\(entry.id)")
            #expect(!entry.transports.isEmpty, "\(entry.id) offers an encrypted way in")
            if let doh = entry.doh { #expect(doh.scheme == "https" && doh.host != nil, "\(entry.id)") }
            if let policy = entry.privacyPolicy { #expect(policy.scheme == "https", "\(entry.id)") }
            for transport in entry.transports {
                let server = try #require(entry.server(transport))
                #expect(server.problem == nil, "\(entry.id) \(transport): \(server.problem ?? "")")
                #expect(server.catalogID == entry.id && server.transport == transport && server.addresses == entry.addresses)
            }
            #expect(entry.server(.plain) == nil)
        }
        let quad9 = try #require(entries.first { $0.id == "quad9" })
        #expect(quad9.transports == [.https, .tls, .quic] && quad9.filtering == .malware && quad9.jurisdiction.code == "CH")
    }

    @Test("the catalog's German and Austrian resolvers, as their operators publish them: Digitalcourage over TLS only, Applied Privacy over HTTPS and TLS")
    func europeanResolvers() throws {
        let entries = try DNSCatalog.load(from: Self.catalogURL)
        let courage = try #require(entries.first { $0.id == "digitalcourage" })
        #expect(courage.transports == [.tls] && courage.dot == "dns3.digitalcourage.de" && courage.jurisdiction.code == "DE")
        #expect(courage.addresses == ["5.9.164.112", "2a01:4f8:251:554::2"] && courage.filtering == .none)
        let applied = try #require(entries.first { $0.id == "applied-privacy" })
        #expect(applied.transports == [.https, .tls] && applied.doh?.absoluteString == "https://doh.applied-privacy.net/query")
        #expect(applied.dot == "dot1.applied-privacy.net" && applied.jurisdiction.code == "AT" && applied.filtering == .none)
        #expect(applied.addresses == ["146.255.56.98", "2a02:1b8:10:234::2"])
    }

    @Test("no resolver in the DNS catalog comes from the one company GuardDog leaves out")
    func noUnwantedResolver() throws {
        let text = try String(contentsOf: Self.catalogURL, encoding: .utf8).lowercased()
        #expect(!text.contains(CatalogTests.unwanted))
        for entry in try DNSCatalog.load(from: Self.catalogURL) {
            let fields = [entry.id, entry.name, entry.operator, entry.description, entry.doh?.absoluteString, entry.dot, entry.doq,
                          entry.privacyPolicy?.absoluteString].compactMap { $0 } + entry.addresses
            #expect(!fields.joined(separator: " ").lowercased().contains(CatalogTests.unwanted), "\(entry.id)")
            #expect(!entry.addresses.contains { $0.hasPrefix("8.8.") || $0.hasPrefix("2001:4860:") }, "\(entry.id)")
        }
    }
}

// MARK: - Failing over

/// Which server is asked first, as they fail and answer; the time is given, never read.
struct ResolverPoolTests {
    let t0 = RuleFixtures.t0

    @Test("the servers are asked in order while both do well")
    func order() {
        let pool = ResolverPool(count: 2)
        #expect(pool.order(at: t0) == [0, 1])
        #expect(ResolverPool(count: 0).order(at: t0).isEmpty)
        #expect(ResolverPool.hedgeDelay == 0.2 && ResolverPool.timeout == 4 && ResolverPool.demotion == 60 && ResolverPool.failuresToDemote == 3)
    }

    @Test("three failures in a row put a server after the other for 60 seconds; then it's first again")
    func demotion() {
        var pool = ResolverPool(count: 2)
        pool.failed(0, reason: "timed out", at: t0)
        pool.failed(0, reason: "timed out", at: t0 + 1)
        #expect(pool.order(at: t0 + 2) == [0, 1], "two aren't enough")
        pool.failed(0, reason: "refused", at: t0 + 2)
        #expect(pool.order(at: t0 + 2) == [1, 0])
        let health = pool.health[0]
        #expect(health.failures == 3 && health.consecutiveFailures == 3 && health.lastFailure == "refused" && health.lastFailureAt == t0 + 2)
        #expect(health.demotedUntil == t0 + 62)
        #expect(pool.order(at: t0 + 61.9) == [1, 0])
        #expect(pool.order(at: t0 + 62) == [0, 1], "back after 60 seconds")
        #expect(pool.health[1] == DNSServerHealth())
        // Still failing when it's back: set aside again at once.
        pool.failed(0, reason: "timed out", at: t0 + 70)
        #expect(pool.order(at: t0 + 70) == [1, 0] && pool.health[0].demotedUntil == t0 + 130)
    }

    @Test("an answer ends a run of failures, and brings a server set aside back at once")
    func successResets() {
        var pool = ResolverPool(count: 2)
        pool.failed(1, reason: "a", at: t0)
        pool.failed(1, reason: "b", at: t0 + 1)
        pool.succeeded(1, milliseconds: 40, at: t0 + 2)
        pool.failed(1, reason: "c", at: t0 + 3)
        pool.failed(1, reason: "d", at: t0 + 4)
        #expect(pool.order(at: t0 + 5) == [0, 1], "two in a row, not four")
        #expect(pool.health[1].failures == 4 && pool.health[1].consecutiveFailures == 2 && pool.health[1].successes == 1)
        pool.failed(1, reason: "e", at: t0 + 5)
        #expect(pool.order(at: t0 + 6) == [0, 1], "server 1 is already last")
        #expect(pool.health[1].isDemoted(at: t0 + 6))
        pool.succeeded(1, milliseconds: 20, at: t0 + 7)
        #expect(!pool.health[1].isDemoted(at: t0 + 7) && pool.health[1].consecutiveFailures == 0)
    }

    @Test("the healthier server is asked first, until both are set aside; one server alone is never set aside")
    func healthier() {
        var pool = ResolverPool(count: 2)
        for second in 0..<3 { pool.failed(0, reason: "x", at: t0 + Double(second)) }
        #expect(pool.order(at: t0 + 10) == [1, 0])
        for second in 10..<13 { pool.failed(1, reason: "x", at: t0 + Double(second)) }
        #expect(pool.order(at: t0 + 20) == [0, 1], "both set aside: as they're set")
        #expect(pool.order(at: t0 + 65) == [0, 1], "server 0 back first")
        #expect(pool.order(at: t0 + 63) == [0, 1])
        var lone = ResolverPool(count: 1)
        for second in 0..<5 { lone.failed(0, reason: "x", at: t0 + Double(second)) }
        #expect(lone.order(at: t0 + 5) == [0] && lone.health[0].demotedUntil == nil)
    }

    @Test("answer times are smoothed; servers that aren't there are ignored")
    func averages() {
        var pool = ResolverPool(count: 2)
        pool.succeeded(0, milliseconds: 100, at: t0)
        #expect(pool.health[0].averageMilliseconds == 100)
        pool.succeeded(0, milliseconds: 50, at: t0)
        #expect(pool.health[0].averageMilliseconds == 90)
        pool.succeeded(5, milliseconds: 1, at: t0)
        pool.failed(-1, reason: "x", at: t0)
        #expect(pool.health[1] == DNSServerHealth() && pool.health.count == 2)
    }
}

// MARK: - Activity

/// The DNS proxy's log, counts and state, on a clock the tests move.
struct DNSActivityTests {
    typealias F = RuleFixtures
    let clock = TestClock()
    let servers = [DNSServer(name: "A", transport: .https, url: URL(string: "https://dns.example.net/dns-query")),
                   DNSServer(name: "B", transport: .tls, host: "dot.example.org")]

    func activity(capacity: Int = 100) -> DNSActivity {
        let clock = clock
        return DNSActivity(capacity: capacity, clock: { clock.now })
    }

    func entry(_ name: String, app: ProcessIdentity? = F.safari, type: String = "A", _ outcome: DNSOutcome = .answered(["192.0.2.1"]),
               encrypted: Bool = true, milliseconds: Double? = 20) -> DNSLogEntry {
        DNSLogEntry(date: clock.now, app: app, name: name, type: type, outcome: outcome, answeredBy: "A · HTTPS", encrypted: encrypted,
                    milliseconds: milliseconds)
    }

    @Test("off, then idle, then active; idle again once lookups stop")
    func offIdleActive() {
        let activity = activity()
        #expect(activity.report() == .off)
        activity.setRunning(true)
        #expect(activity.report().state == .idle && activity.report().startedAt == clock.now && activity.report().isRunning)
        clock.advance(10)
        activity.record(entry("www.example.com"))
        let report = activity.report()
        #expect(report.state == .active && report.lookups == 1 && report.recentLookups == 1 && report.recentSuccessRate == 1)
        clock.advance(180)
        #expect(activity.report().state == .idle && activity.report().recentLookups == 1, "no lookups lately, though some in 5 minutes")
        activity.setRunning(false)
        #expect(activity.report().state == .off && activity.report().startedAt == nil)
    }

    @Test("degraded: a lookup failed, one fell back to the network's servers, or a server is set aside")
    func degraded() {
        let failed = activity()
        failed.setRunning(true)
        failed.record(entry("a.example.com"))
        failed.record(entry("b.example.com", .failed("timed out")))
        #expect(failed.report().state == .degraded && failed.report().failed == 1 && failed.report().recentFailures == 1)

        let fellBack = activity()
        fellBack.setRunning(true)
        fellBack.record(entry("a.example.com", encrypted: false), fellBack: true)
        #expect(fellBack.report().state == .degraded && fellBack.report().fellBack == 1)

        let setAside = activity()
        setAside.setRunning(true)
        setAside.setServers(servers)
        for _ in 0..<2 { setAside.failed(0, reason: "timed out") }
        setAside.record(entry("a.example.com"))
        #expect(setAside.report().state == .active, "two failures don't set a server aside")
        setAside.failed(0, reason: "timed out")
        #expect(setAside.report().state == .degraded && setAside.order() == [1, 0])
        #expect(setAside.report().servers.map(\.health.consecutiveFailures) == [3, 0])
        clock.advance(61)
        setAside.record(entry("b.example.com"))
        #expect(setAside.report().state == .active && setAside.order() == [0, 1])
    }

    @Test("failing: half or more of five or more recent lookups failed; fewer lookups, or fewer failures, is only degraded")
    func failing() {
        let activity = activity()
        activity.setRunning(true)
        for index in 0..<4 { activity.record(entry("n\(index).example.com", .failed("timed out"))) }
        #expect(activity.report().state == .degraded, "4 lookups are too few to call it failing")
        activity.record(entry("ok0.example.com"))
        #expect(activity.report().state == .failing && activity.report().recentSuccessRate == 1.0 / 5, "4 of 5 failed")
        for index in 1...3 { activity.record(entry("ok\(index).example.com")) }
        #expect(activity.report().state == .failing, "4 of 8: half is enough")
        activity.record(entry("ok4.example.com"))
        #expect(activity.report().state == .degraded, "4 of 9")
        clock.advance(301)
        activity.record(entry("later.example.com"))
        #expect(activity.report().state == .active, "the failures are more than 5 minutes old")
        #expect(activity.report().failed == 4 && activity.report().lookups == 10 && activity.report().recentLookups == 1)
    }

    @Test("the last 5 minutes: older lookups leave the recent counts but not the totals; blocked ones don't count toward the time")
    func window() {
        let activity = activity()
        activity.setRunning(true)
        activity.record(entry("a.example.com", milliseconds: 10))
        clock.advance(100)
        activity.record(entry("b.example.com", milliseconds: 30))
        activity.record(entry("ads.example.net", .blocked("example.net"), milliseconds: 0.1))
        #expect(activity.report().averageMilliseconds == 20 && activity.report().recentLookups == 3 && activity.report().blocked == 1)
        clock.advance(199)
        #expect(activity.report().recentLookups == 3, "299 seconds on, the first is still recent")
        clock.advance(2)
        let report = activity.report()
        #expect(report.recentLookups == 2 && report.lookups == 3 && report.averageMilliseconds == 30)
        clock.advance(300)
        #expect(activity.report().recentLookups == 0 && activity.report().averageMilliseconds == nil && activity.report().recentSuccessRate == nil)
    }

    @Test("the log keeps the newest lookups up to its capacity, newest first, however often it wraps")
    func ringBuffer() {
        let activity = activity(capacity: 3)
        for index in 1...5 { activity.record(entry("n\(index).example.com")) }
        #expect(activity.entries(DNSLogQuery()).map(\.name) == ["n5.example.com", "n4.example.com", "n3.example.com"])
        #expect(activity.entries(DNSLogQuery(limit: 2)).map(\.name) == ["n5.example.com", "n4.example.com"])
        #expect(activity.entries(DNSLogQuery(limit: -1)).isEmpty)
        for index in 6...10 { activity.record(entry("n\(index).example.com")) }
        #expect(activity.entries(DNSLogQuery()).map(\.name) == ["n10.example.com", "n9.example.com", "n8.example.com"])
        #expect(activity.report().lookups == 10)
        let small = self.activity(capacity: 5)
        for index in 1...2 { small.record(entry("m\(index).example.com")) }
        #expect(small.entries(DNSLogQuery()).map(\.name) == ["m2.example.com", "m1.example.com"])
    }

    @Test("the log's search covers names, apps and types; its filters show blocked lookups, errors (no answer, or the server's error) or unencrypted lookups")
    func query() {
        let activity = activity()
        activity.record(entry("www.example.com"))
        activity.record(entry("imap.mail.example.net", app: F.mail, type: "AAAA"))
        activity.record(entry("ads.example.net", .blocked("example.net"), encrypted: false))
        activity.record(entry("sync.example.org", app: F.syncTool, .failed("timed out"), encrypted: false))
        activity.record(entry("printer.local", app: nil, encrypted: false))
        var servfail = entry("status.example.org", app: F.curl, .answered([]))
        servfail.responseCode = 2
        activity.record(servfail)
        var missing = entry("old-mirror.example", app: F.curl, .noSuchName)
        missing.responseCode = 3
        activity.record(missing)
        func names(_ search: String = "", _ show: DNSLogQuery.Show = .all) -> [String] {
            activity.entries(DNSLogQuery(search: search, show: show)).map(\.name)
        }
        #expect(names().count == 7)
        #expect(names("", .errors) == ["status.example.org", "sync.example.org"], "no such domain is an answer, not an error")
        #expect(names("  EXAMPLE.net ") == ["ads.example.net", "imap.mail.example.net"])
        #expect(names("mail") == ["imap.mail.example.net"], "by name and by app")
        #expect(names("safari") == ["ads.example.net", "www.example.com"])
        #expect(names("aaaa") == ["imap.mail.example.net"])
        #expect(names("aa").isEmpty, "a type is matched whole")
        #expect(names("", .blocked) == ["ads.example.net"])
        #expect(names("", .unencrypted) == ["printer.local", "sync.example.org"], "a blocked name never left the Mac")
        #expect(names("sync", .blocked).isEmpty)
    }

    @Test("new servers start their health over; the same servers again keep it")
    func serverHealth() {
        let activity = activity()
        activity.setServers(servers)
        activity.succeeded(0, milliseconds: 12)
        activity.setServers(servers)
        #expect(activity.report().servers.map(\.health.successes) == [1, 0])
        #expect(activity.report().servers.map(\.server) == servers)
        activity.setServers(Array(servers.reversed()))
        #expect(activity.report().servers.map(\.health.successes) == [0, 0])
        activity.setNetworkServers(["192.168.1.1"])
        #expect(activity.report().networkServers == ["192.168.1.1"])
    }
}

// MARK: - The filter and names

/// Blocking listed names by DNS, the filter's own connections, and names kept for each app.
struct DNSFilterTests {
    typealias F = RuleFixtures
    let clock = TestClock()
    let environment = FixedEnvironment(bootSession: "boot-1", sessions: [501: LoginSession(userID: 501, sessionID: "257")])

    func core(_ rules: [Rule] = [], mode: FilterMode = .ask, blocksListedNames: Bool = true,
              listed: BlocklistContent? = BlocklistContent(domains: ["example.com"])) throws -> FilterCore {
        let clock = clock
        let core = FilterCore(rules: rules, settings: FilterSettings(mode: mode, hasChosenMode: true,
                                                                     dns: DNSSettings(isOn: true, blocksListedNames: blocksListedNames)),
                              environment: environment, clock: { clock.now })
        if let listed {
            let id = UUID()
            try core.saveBlocklist(Blocklist(id: id, name: "List", subscription: Subscription(url: URL(string: "https://lists.example.net/a.txt")!)))
            core.subscriptionUpdated(id, content: .blocklist(listed), at: clock.now)
            core.rebuildBlocklistIndex()
        }
        return core
    }

    @Test("a listed name is answered \"no such name\" when Settings say so, for an app or none, and the entry counts it")
    func listedName() throws {
        let core = try core()
        #expect(core.dnsBlock("www.example.com", app: F.safari) == "example.com")
        #expect(core.dnsBlock("Example.COM.", app: nil) == "example.com")
        #expect(core.dnsBlock("www.example.org", app: F.safari) == nil)
        #expect(core.dnsBlock("notexample.com", app: F.safari) == nil)
        #expect(core.blocklistEntries(BlocklistEntryQuery()).entries.first?.useCount == 2)
    }

    @Test("no DNS blocking with the setting off, the filter off, nothing listed, or the entry turned off")
    func notBlocked() throws {
        #expect(try core(blocksListedNames: false).dnsBlock("www.example.com", app: F.safari) == nil)
        #expect(try core(listed: nil).dnsBlock("www.example.com", app: F.safari) == nil)
        let core = try core()
        var settings = core.currentSettings
        settings.filterSwitch = .offUntil(clock.now + 60)
        core.setSettings(settings)
        #expect(core.dnsBlock("www.example.com", app: F.safari) == nil)
        clock.advance(60)
        #expect(core.dnsBlock("www.example.com", app: F.safari) == "example.com", "on again by itself")
        core.setEntries(["example.com"], enabled: false)
        #expect(core.dnsBlock("www.example.com", app: F.safari) == nil)
    }

    @Test("an app's own exception (a rule for the host, a high-priority rule) lets its lookups through, for that app only: catches ranks compared backwards")
    func exceptionsWin() throws {
        let host = F.rule(.program(ProgramMatch(identity: F.safari)), .hosts(["www.example.com"]), action: .allow)
        let high = F.rule(.program(ProgramMatch(identity: F.mail)), .any, action: .allow, priority: .high)
        let core = try core([host, high])
        #expect(core.dnsBlock("www.example.com", app: F.safari) == nil)
        #expect(core.dnsBlock("cdn.example.com", app: F.safari) == "example.com", "the rule is for one host")
        #expect(core.dnsBlock("anything.example.com", app: F.mail) == nil)
        #expect(core.dnsBlock("www.example.com", app: F.curl) == "example.com")
        #expect(core.dnsBlock("www.example.com", app: nil) == "example.com", "with no app, no app's rule applies")
        // As the same apps' connections are decided.
        #expect(core.decide(F.flow(app: F.safari), presenter: .helper) == .allow(FlowVerdict(.allowed, .rule, rule: host.id)))
        #expect(core.decide(F.flow(app: F.mail), presenter: .helper) == .allow(FlowVerdict(.allowed, .rule, rule: high.id)))
    }

    @Test("an app allowed everywhere still has listed names answered \"no such name\", as its connections to them are denied: catches ranks compared backwards")
    func appWideLoses() throws {
        let appWide = F.rule(.program(ProgramMatch(identity: F.safari)), .any, action: .allow, direction: .both)
        let core = try core([appWide])
        #expect(core.dnsBlock("www.example.com", app: F.safari) == "example.com")
        #expect(core.decide(F.flow(), presenter: .helper) == .deny(FlowVerdict(.denied, .blocklist, entry: "example.com")))
    }

    @Test("an app's exception for the host on the web's port lets its lookups through, as the doc says: catches a lookup checked with no port")
    func exceptionOnWebPort() throws {
        // What an alert's "only this port" answer makes for www.example.com.
        let host = F.rule(.program(ProgramMatch(identity: F.safari)), .hosts(["www.example.com"]), action: .allow, ports: .single(443), transport: .tcp)
        let core = try core([host])
        #expect(core.decide(F.flow(), presenter: .helper) == .allow(FlowVerdict(.allowed, .rule, rule: host.id)), "its connections are allowed")
        #expect(core.dnsBlock("www.example.com", app: F.safari) == nil)
    }

    @Test("the filter's own connections are allowed even in Deny Silently mode, and make no rule; no one else's are")
    func exemptProcess() throws {
        let denyAll = F.rule(.any, action: .deny, direction: .both, priority: .override)
        for rules in [[], [denyAll]] {
            let core = try core(rules, mode: .denySilently, listed: nil)
            #expect(core.exemptProcessID == nil)
            core.exemptProcessID = 4_242
            var own = F.flow(app: F.syncTool, host: "dns.example.net", address: "192.0.2.53", port: 443)
            own.pid = 4_242
            #expect(core.decide(own, presenter: .helper) == .allow(.exempt))
            #expect(core.currentRules.count == rules.count, "no rule made for it")
            var other = own
            other.pid = 4_243
            guard case .deny = core.decide(other, presenter: .helper) else { Issue.record("another process was let through"); continue }
            core.exemptProcessID = nil
            guard case .deny = core.decide(own, presenter: .helper) else { Issue.record("still exempt"); continue }
        }
    }

    @Test("two apps that looked up different names for one address each get their own name back; others get the latest")
    func namesPerApp() throws {
        let cache = NameCache()
        let t0 = F.t0
        let safari = F.safari.key, mail = F.mail.key
        cache.learn(name: "www.example.com", address: "192.0.2.7", ttl: 300, app: safari, at: t0)
        cache.learn(name: "cdn.example.org", address: "192.0.2.7", ttl: 300, app: mail, at: t0 + 1)
        #expect(cache.name(for: "192.0.2.7", app: safari, at: t0 + 2) == "www.example.com")
        #expect(cache.name(for: "192.0.2.7", app: mail, at: t0 + 2) == "cdn.example.org")
        #expect(cache.name(for: "192.0.2.7", app: F.curl.key, at: t0 + 2) == "cdn.example.org")
        #expect(cache.name(for: "192.0.2.7", at: t0 + 2) == "cdn.example.org")
        // A whole answer, for another app: its name is now the latest, and both apps that asked for it keep it.
        cache.learn(try #require(DNSMessage(Data(DNSBytes.answer()))), app: F.curl.key, at: t0 + 3)
        #expect(cache.name(for: "192.0.2.7", at: t0 + 4) == "www.example.com")
        #expect(cache.name(for: "192.0.2.7", app: mail, at: t0 + 4) == "cdn.example.org")
        #expect(cache.name(for: "2001:db8:0::7", app: F.curl.key, at: t0 + 4) == "www.example.com")
        cache.learn(name: "www.example.com", address: "192.0.2.7", ttl: 300, app: mail, at: t0 + 5)
        #expect(cache.name(for: "192.0.2.7", app: mail, at: t0 + 6) == "www.example.com", "its latest lookup")
        #expect(cache.name(for: "192.0.2.7", app: safari, at: t0 + 6) == "www.example.com")
    }
}

// MARK: - The sample

struct SampleDNSTests {
    static func blocked(_ name: String, _ app: ProcessIdentity) -> String? { name == "ads.example.net" ? "example.net" : nil }

    @Test("the sample's DNS activity is the same every time for the same moment")
    func deterministic() {
        let now = RuleFixtures.t0
        let one = SampleTraffic.dnsActivity(settings: SampleTraffic.dnsSettings, now: now, blocked: Self.blocked)
        let two = SampleTraffic.dnsActivity(settings: SampleTraffic.dnsSettings, now: now, blocked: Self.blocked)
        let entries = one.entries(DNSLogQuery(limit: 10_000))
        #expect(entries.count > 50)
        #expect(entries == two.entries(DNSLogQuery(limit: 10_000)))
        #expect(entries.allSatisfy { $0.date < now && $0.date >= now - 600 })
        let a = one.report(), b = two.report()
        #expect(a.servers == b.servers && a.lookups == b.lookups && a.blocked == b.blocked && a.fellBack == b.fellBack)
        #expect(a.startedAt == now - 600)
        let later = SampleTraffic.dnsActivity(settings: SampleTraffic.dnsSettings, now: now + 3_600, blocked: Self.blocked)
        #expect(later.entries(DNSLogQuery(limit: 10_000)).map(\.name) == entries.map(\.name), "the same lookups, later")
    }

    @Test("the sample's report: running, with both servers' health, listed names blocked, the network's servers known")
    func report() {
        let settings = SampleTraffic.dnsSettings
        let activity = SampleTraffic.dnsActivity(settings: settings, now: Date(), blocked: Self.blocked)
        let report = activity.report()
        #expect(report.isRunning && report.state == .active, "its failures were more than 5 minutes ago")
        #expect(report.servers.map(\.server) == settings.servers)
        #expect(report.servers.allSatisfy { $0.health.successes > 0 && $0.health.averageMilliseconds != nil })
        #expect(report.recentLookups > 0 && report.averageMilliseconds != nil && report.networkServers == ["192.168.1.1"])
        #expect(report.lookups == activity.entries(DNSLogQuery(limit: 10_000)).count)
        let blocked = activity.entries(DNSLogQuery(show: .blocked))
        #expect(!blocked.isEmpty && blocked.count == report.blocked)
        #expect(blocked.allSatisfy { $0.name == "ads.example.net" && $0.outcome == .blocked("example.net") && $0.answeredBy == "GuardDog" })
        let off = SampleTraffic.dnsActivity(settings: DNSSettings(), now: Date(), blocked: Self.blocked)
        #expect(off.report().state == .off && off.entries(DNSLogQuery()).isEmpty)
    }

    @Test("the sample's lookups no server answered: sent to the network's servers, or, when Settings say not to, failed as the proxy logs them: catches failures shown as unencrypted lookups")
    func unreachable() {
        var settings = SampleTraffic.dnsSettings
        let fallingBack = SampleTraffic.dnsActivity(settings: settings, now: RuleFixtures.t0, blocked: Self.blocked)
        let fellBack = fallingBack.entries(DNSLogQuery(search: "sync.example.org", limit: 10_000))
        #expect(!fellBack.isEmpty && fallingBack.report().fellBack == fellBack.count)
        #expect(fellBack.allSatisfy { !$0.encrypted && $0.answeredBy == DNSRouteReason.unreachable.title && !$0.outcome.isFailure })

        settings.whenUnreachable = .fail
        let failing = SampleTraffic.dnsActivity(settings: settings, now: RuleFixtures.t0, blocked: Self.blocked)
        let errors = failing.entries(DNSLogQuery(show: .errors, limit: 10_000))
        let failed = errors.filter(\.outcome.isFailure)
        #expect(errors.contains { $0.status == .serverError }, "the server's errors too")
        #expect(!failed.isEmpty && failing.report().fellBack == 0 && failing.report().failed == failed.count)
        #expect(failed.allSatisfy { $0.name == "sync.example.org" && $0.answeredBy == "Nobody" && $0.encrypted })
        #expect(!failing.entries(DNSLogQuery(show: .unencrypted, limit: 10_000)).contains { $0.outcome.isFailure })
    }

    @Test("testing a server in the sample: one from the catalog answers, another can't be found, a bad one says why")
    func serverTest() {
        let quad9 = SampleTraffic.dnsSettings.servers[0]
        #expect(SampleTraffic.dnsTest(quad9).succeeded && SampleTraffic.dnsTest(quad9).name == DNSTestName.wellKnown)
        var other = quad9
        other.catalogID = nil
        #expect(!SampleTraffic.dnsTest(other).succeeded)
        other.url = URL(string: "http://dns.example.net/dns-query")
        #expect(SampleTraffic.dnsTest(other).message == other.problem)
    }

    @Test("testing with a name in the sample: a made-up one doesn't exist, as it shouldn't; a typed one has an address, the same each time")
    func serverTestNames() {
        let quad9 = SampleTraffic.dnsSettings.servers[0]
        let random = SampleTraffic.dnsTest(quad9, name: "k3j9x0q2m7ab.example.com")
        #expect(random.succeeded && random.noSuchName && random.addresses.isEmpty && random.name == "k3j9x0q2m7ab.example.com")
        let typed = SampleTraffic.dnsTest(quad9, name: "www.pugglesoft.com")
        #expect(typed.succeeded && typed.addresses == ["198.51.100.40"])
        let other = SampleTraffic.dnsTest(quad9, name: "news.example.org")
        #expect(other.succeeded && other.addresses.count == 1 && other.addresses == SampleTraffic.dnsTest(quad9, name: "news.example.org").addresses)
    }

    @Test("the sample shows every figure: each server's connection, reuse and last failure, the second server's share, the servers asked unencrypted, a server's error in the log")
    func figures() {
        // Made up until now: the servers asked unencrypted are listed for an hour after their last lookup.
        let now = Date()
        let activity = SampleTraffic.dnsActivity(settings: SampleTraffic.dnsSettings, now: now, blocked: Self.blocked)
        let report = activity.report()
        #expect(report.successRate.map { $0 > 0.9 && $0 <= 1 } == true && report.answeredMilliseconds != nil && report.lastLookupAt != nil)
        #expect(report.secondaryShare.map { $0 > 0 && $0 < 0.5 } == true)
        for server in report.servers {
            let connection = server.health.connection
            #expect(connection?.tlsVersion == "TLS 1.3" && connection?.local?.hasPrefix("192.168.1.20:") == true && connection?.connectedAt != nil)
            #expect(server.health.reuseRate.map { $0 > 0 && $0 < 1 } == true && server.health.lastLookupAt != nil)
            #expect(server.health.status(at: now) == .answering)
        }
        #expect(report.servers[0].health.connection?.httpVersion == "HTTP/2" && report.servers[0].health.connection?.remote == "9.9.9.9:443")
        #expect(report.servers[1].health.connection?.httpVersion == nil && report.servers[1].health.connection?.remote == "1.1.1.1:853")
        #expect(report.servers.contains { $0.health.lastFailure != nil && $0.health.lastFailureAt != nil })
        #expect(Set(report.plainServers.map(\.title)) == ["Network’s DNS · 192.168.1.1", "Exception’s server · 192.168.1.53"])
        #expect(report.plainServers.allSatisfy { $0.health.connection?.remote?.hasSuffix(":53") == true && $0.health.reuseRate == 0 })
        let entries = activity.entries(DNSLogQuery(limit: 10_000))
        #expect(entries.contains { $0.status == .serverError } && entries.contains { $0.status == .noSuchName })
        #expect(entries.contains { $0.answeredByTitle == "Exception’s server · 192.168.1.53" })
        #expect(entries.filter { !$0.encrypted && !$0.outcome.isBlocked }.allSatisfy { $0.server != nil })
        #expect(entries.allSatisfy { $0.milliseconds != nil })
        #expect(SampleTraffic.dnsSettings.exceptions.contains { $0.hasServer } && SampleTraffic.dnsSettings.exceptions.contains { $0.profileID != nil })
    }
}

// MARK: - Testing a server

struct DNSTestNameTests {
    @Test("a made-up name is new each time, twelve letters and digits under the example domain")
    func random() {
        let one = DNSTestName.random(), two = DNSTestName.random()
        #expect(one != two && HostName.isPlausible(one) && DNSRouting.covers(DNSTestName.randomDomain, one))
        let label = one.split(separator: ".")[0]
        #expect(label.count == 12 && label.allSatisfy { ($0.isLowercase && $0.isASCII) || $0.isNumber })
        #expect(DNSRouting.route(one, settings: SampleTraffic.dnsSettings, system: [SystemResolver(servers: ["192.168.1.1"])]) == .chosen,
                "it goes where any lookup goes")
    }

    @Test("a typed name is trimmed, lowercased and written in Punycode; one that can't be a name is refused")
    func typed() {
        #expect(DNSTestName.ascii("  WWW.Example.COM. ") == "www.example.com")
        #expect(DNSTestName.ascii("bücher.example") == "xn--bcher-kva.example")
        for text in ["", "  ", "not a name", "localhost", "a..example.com", "-a.example.com", "http://example.com"] {
            #expect(DNSTestName.ascii(text) == nil, "\(text)")
        }
    }

    @Test("what a test's answer says: addresses, the name doesn't exist (as it should for a made-up name, not the well-known one), no address, or the server's error")
    func reading() throws {
        let found = DNSTestResult.reading(Data(DNSBytes.answer()), name: "www.example.com", milliseconds: 20, expectsName: true)
        #expect(found.succeeded && found.addresses == ["192.0.2.7", "2001:db8::7"] && found.message == "The server answered." && !found.noSuchName)
        #expect(found.milliseconds == 20 && found.name == "www.example.com")
        let missing = Data(DNSBytes.answer(code: .nameError))
        let madeUp = DNSTestResult.reading(missing, name: "k3j9x0q2m7ab.example.com", milliseconds: 30, expectsName: false)
        #expect(madeUp.succeeded && madeUp.noSuchName && madeUp.message == "The server says k3j9x0q2m7ab.example.com doesn’t exist.")
        let wellKnown = DNSTestResult.reading(missing, name: "example.com", milliseconds: 30, expectsName: true)
        #expect(!wellKnown.succeeded && wellKnown.noSuchName)
        let servfail = DNSTestResult.reading(Data(DNSBytes.answer(code: .serverFailure)), name: "example.com", milliseconds: 30, expectsName: true)
        #expect(!servfail.succeeded && servfail.message == "The server couldn’t find an answer (SERVFAIL).")
        let empty = try #require(DNSQuery(DNSQuery.make(name: "example.com", id: 7))).reply(.noError)
        #expect(!DNSTestResult.reading(empty, name: "example.com", milliseconds: 5, expectsName: true).succeeded)
        #expect(DNSTestResult.reading(empty, name: "example.com", milliseconds: 5, expectsName: true).message
            == "The server answered, but gave no address for example.com.")
        #expect(DNSTestResult.reading(empty, name: "x.example.com", milliseconds: 5, expectsName: false).succeeded)
        let nonsense = DNSTestResult.reading(Data("nonsense".utf8), name: "example.com", milliseconds: 5, expectsName: true)
        #expect(!nonsense.succeeded && nonsense.message == "The server’s answer isn’t a DNS message." && nonsense.milliseconds == nil)
    }
}
