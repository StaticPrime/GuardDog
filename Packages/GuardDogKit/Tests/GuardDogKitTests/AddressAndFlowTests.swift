import Foundation
import Testing
@testable import GuardDogKit

/// Addresses are read from text the way the filter is given them, and placed: this Mac, the local network, the internet.
struct IPAddressTests {
    @Test("reads IPv4, IPv6, zones and IPv4-mapped addresses")
    func parses() throws {
        #expect(try #require(IPAddress("192.0.2.1")).bytes == [192, 0, 2, 1])
        #expect(try #require(IPAddress("2001:db8::1")).bytes.count == 16)
        #expect(IPAddress("fe80::1%en0")?.description == "fe80::1")
        #expect(IPAddress("[2001:db8::1]")?.description == "2001:db8::1")
        // An IPv4 address carried in IPv6 is the IPv4 address: one host, one row.
        #expect(IPAddress("::ffff:192.0.2.1") == IPAddress("192.0.2.1"))
        for text in ["", "example.com", "192.0.2", "300.1.1.1", "2001:db8::1::2", "localhost"] {
            #expect(IPAddress(text) == nil, "\(text)")
        }
    }

    @Test("writes addresses back as they're read")
    func roundTrips() {
        for text in ["10.0.0.1", "255.255.255.255", "2001:db8::abcd", "::1", "fe80::1"] {
            #expect(IPAddress(text)?.description == text)
        }
    }

    @Test("places addresses: this Mac, the local network, many devices, the internet")
    func scopes() {
        let expected: [(String, IPAddress.Scope)] = [
            ("127.0.0.1", .loopback), ("::1", .loopback),
            ("10.1.2.3", .localNetwork), ("172.16.0.1", .localNetwork), ("172.31.255.1", .localNetwork), ("192.168.1.1", .localNetwork),
            ("169.254.10.1", .localNetwork), ("100.64.0.1", .localNetwork), ("fe80::1", .localNetwork), ("fd00::1", .localNetwork),
            ("224.0.0.251", .multicast), ("ff02::fb", .multicast), ("255.255.255.255", .broadcast),
            ("172.32.0.1", .internet), ("192.0.2.1", .internet), ("2001:db8::1", .internet), ("8.8.4.4", .internet),
        ]
        for (text, scope) in expected {
            #expect(IPAddress(text)?.scope == scope, "\(text)")
        }
    }
}

/// What the filter says about a connection, in the Monitor's words.
struct FlowFactsTests {
    @Test("host names are written as people write them, and an address given as a name isn't a name")
    func cleansHostnames() {
        #expect(FlowFacts.cleanHostname("WWW.Example.COM.") == "www.example.com")
        #expect(FlowFacts.cleanHostname("  ") == nil)
        #expect(FlowFacts.cleanHostname("192.0.2.1") == nil)
        #expect(FlowFacts.cleanHostname("2001:db8::1") == nil)
    }

    @Test("a connection is listed under its host's name, else its address")
    func remoteName() {
        let named = Fixtures.flow(host: "Example.com", address: "192.0.2.1")
        #expect(named.remoteName == "example.com")
        let unnamed = Fixtures.flow(host: nil, address: "192.0.2.1")
        #expect(unnamed.remoteName == "192.0.2.1")
    }

    @Test("the transport comes from the socket's protocol, else its type")
    func transport() {
        #expect(TransportProtocol(socketProtocol: 6, socketType: 0) == .tcp)
        #expect(TransportProtocol(socketProtocol: 17, socketType: 0) == .udp)
        #expect(TransportProtocol(socketProtocol: 1, socketType: 3) == .icmp)
        #expect(TransportProtocol(socketProtocol: 58, socketType: 3) == .icmp)
        #expect(TransportProtocol(socketProtocol: 0, socketType: 1) == .tcp)
        #expect(TransportProtocol(socketProtocol: 0, socketType: 2) == .udp)
        #expect(TransportProtocol(socketProtocol: 0, socketType: 3) == .other)
    }

    @Test("endpoints write IPv6 addresses in brackets")
    func endpoints() {
        #expect(NetworkEndpoint(address: "192.0.2.1", port: 443).description == "192.0.2.1:443")
        #expect(NetworkEndpoint(address: "2001:db8::1", port: 443).description == "[2001:db8::1]:443")
    }
}

enum Fixtures {
    static let safari = SampleTraffic.safari
    static let curl = SampleTraffic.curl
    static let terminal = SampleTraffic.terminal

    static func flow(id: UUID = UUID(), app: ProcessIdentity = safari, via: ProcessIdentity? = nil, host: String?, address: String,
                     port: UInt16 = 443, direction: FlowDirection = .outgoing, transport: TransportProtocol = .tcp,
                     started: Date = Date(timeIntervalSince1970: 1_000)) -> FlowFacts {
        FlowFacts(id: id, started: started, direction: direction, transport: transport, remote: NetworkEndpoint(address: address, port: port),
                  local: NetworkEndpoint(address: "192.168.1.5", port: 50_000), remoteHostname: host, app: app, via: via, pid: 400)
    }
}
