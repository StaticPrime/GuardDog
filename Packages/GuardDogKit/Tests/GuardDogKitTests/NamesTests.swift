import Foundation
import Testing
@testable import GuardDogKit

/// Naming connections: DNS answers, TLS greetings, HTTP requests, and the domains names belong to.
struct NamesTests {
    /// A DNS response to "www.example.com" (A): an alias to edge.example.net, then that name's address, with the
    /// names compressed as resolvers send them.
    static func response(id: UInt16 = 0x1234, address: [UInt8] = [192, 0, 2, 7], ttl: UInt32 = 300) -> [UInt8] {
        var bytes: [UInt8] = [UInt8(id >> 8), UInt8(id & 0xFF), 0x81, 0x80, 0, 1, 0, 2, 0, 0, 0, 0]
        // Question at offset 12.
        bytes += [3] + Array("www".utf8) + [7] + Array("example".utf8) + [3] + Array("com".utf8) + [0, 0, 1, 0, 1]
        // CNAME: owner → pointer to 12; target edge.example.net, written out.
        let target: [UInt8] = [4] + Array("edge".utf8) + [7] + Array("example".utf8) + [3] + Array("net".utf8) + [0]
        let cnameOffset = bytes.count
        bytes += [0xC0, 12, 0, 5, 0, 1] + Self.u32(ttl) + [0, UInt8(target.count)] + target
        // A: owner → pointer to the target inside the CNAME's data.
        let targetOffset = cnameOffset + 12
        bytes += [0xC0, UInt8(targetOffset), 0, 1, 0, 1] + Self.u32(ttl) + [0, 4] + address
        return bytes
    }

    static func u32(_ value: UInt32) -> [UInt8] {
        [UInt8(value >> 24), UInt8(value >> 16 & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)]
    }

    @Test("a DNS answer's address belongs to the name asked for, through its alias")
    func dnsAnswer() throws {
        let message = try #require(DNSMessage(Data(Self.response())))
        #expect(message.isResponse && message.id == 0x1234)
        #expect(message.questions == ["www.example.com"])
        #expect(message.answers == [DNSMessage.Answer(name: "www.example.com", address: "192.0.2.7", ttl: 300)])
    }

    @Test("DNS over TCP: messages after their lengths; a cut-short one is left out")
    func dnsStream() {
        let one = Self.response(id: 1), two = Self.response(id: 2, address: [192, 0, 2, 8])
        var stream = Data([UInt8(one.count >> 8), UInt8(one.count & 0xFF)] + one + [UInt8(two.count >> 8), UInt8(two.count & 0xFF)] + two)
        stream += Data([0, 40, 1, 2, 3])
        #expect(DNSMessage.messages(inStream: stream).map(\.id) == [1, 2])
    }

    @Test("damaged DNS bytes are read as nothing: catches a loop on a pointer to itself")
    func dnsDamaged() {
        #expect(DNSMessage(Data([1, 2, 3])) == nil)
        var looping: [UInt8] = [0, 1, 0x81, 0x80, 0, 1, 0, 0, 0, 0, 0, 0]
        looping += [0xC0, 12, 0, 1, 0, 1]
        #expect(DNSMessage(Data(looping)) == nil)
        var cut = Self.response()
        cut.removeLast(3)
        #expect(DNSMessage(Data(cut)) == nil)
    }

    @Test("the name cache names an address by the latest answer, however the address is written")
    func nameCache() {
        let cache = NameCache()
        let t0 = Date(timeIntervalSince1970: 1_000)
        cache.learn(try! #require(DNSMessage(Data(Self.response()))), at: t0)
        #expect(cache.name(for: "192.0.2.7", at: t0) == "www.example.com")
        cache.learn(name: "Api.Example.com.", address: "2001:db8:0:0::1", ttl: 30, at: t0)
        #expect(cache.name(for: "2001:db8::1", at: t0) == "api.example.com")
        cache.learn(name: "cdn.example.org", address: "192.0.2.7", ttl: 30, at: t0 + 1)
        #expect(cache.names(for: "192.0.2.7", at: t0 + 2) == ["cdn.example.org", "www.example.com"])
        // Kept an hour at least, whatever the answer said; then gone.
        #expect(cache.name(for: "2001:db8::1", at: t0 + 3_000) == "api.example.com")
        #expect(cache.name(for: "2001:db8::1", at: t0 + 3_700) == nil)
    }

    @Test("the name cache keeps at most its capacity, letting the oldest addresses go")
    func nameCacheCapacity() {
        let cache = NameCache(capacity: 3)
        for index in 1...5 { cache.learn(name: "host\(index).example.com", address: "192.0.2.\(index)", ttl: 60) }
        #expect(cache.count == 3)
        #expect(cache.name(for: "192.0.2.1") == nil && cache.name(for: "192.0.2.5") == "host5.example.com")
    }

    /// A TLS 1.3 ClientHello for a name, as a browser starts a connection.
    static func clientHello(_ name: String) -> Data {
        let host = Array(name.utf8)
        let sni: [UInt8] = [0, 0] + [UInt8((host.count + 5) >> 8), UInt8((host.count + 5) & 0xFF)]
            + [UInt8((host.count + 3) >> 8), UInt8((host.count + 3) & 0xFF), 0, UInt8(host.count >> 8), UInt8(host.count & 0xFF)] + host
        let other: [UInt8] = [0, 0x2B, 0, 3, 2, 3, 4] // supported_versions
        let extensions = other + sni
        var body: [UInt8] = [3, 3] + [UInt8](repeating: 7, count: 32) + [32] + [UInt8](repeating: 9, count: 32)
        body += [0, 4, 0x13, 0x01, 0x13, 0x02, 1, 0]
        body += [UInt8(extensions.count >> 8), UInt8(extensions.count & 0xFF)] + extensions
        let handshake: [UInt8] = [1, 0, UInt8(body.count >> 8), UInt8(body.count & 0xFF)] + body
        return Data([0x16, 3, 1, UInt8(handshake.count >> 8), UInt8(handshake.count & 0xFF)] + handshake)
    }

    @Test("the server name is read from a TLS greeting and from an HTTP request")
    func firstBytes() {
        #expect(FirstBytes.tlsServerName(in: Self.clientHello("WWW.Example.com")) == "www.example.com")
        #expect(FirstBytes.serverName(in: Self.clientHello("api.example.org"))?.source == .tls)
        let request = Data("GET /index.html HTTP/1.1\r\nUser-Agent: curl/8\r\nHost: example.net:8080\r\n\r\n".utf8)
        #expect(FirstBytes.httpHost(in: request) == "example.net")
        #expect(FirstBytes.serverName(in: request)?.source == .http)
        let v6 = Data("HEAD / HTTP/1.1\r\nHost: [2001:db8::1]:80\r\n\r\n".utf8)
        #expect(FirstBytes.httpHost(in: v6) == nil)
    }

    @Test("a greeting that hasn't all arrived says how much more to wait for")
    func lengthNeeded() {
        let hello = Self.clientHello("www.example.com")
        #expect(FirstBytes.lengthNeeded(hello.prefix(100)) == hello.count)
        #expect(FirstBytes.lengthNeeded(hello) == nil)
        #expect(FirstBytes.lengthNeeded(Data("GET / HTTP/1.1\r\n".utf8)) == nil)
        #expect(FirstBytes.lengthNeeded(Data([0x16, 3, 1, 0xFF, 0xFF])) == nil, "more than a record holds")
    }

    @Test("bytes that aren't a greeting or a request give no name: catches reading past a short ClientHello")
    func firstBytesOther() {
        #expect(FirstBytes.serverName(in: Data("SSH-2.0-OpenSSH_9.6\r\n".utf8)) == nil)
        let hello = Self.clientHello("www.example.com")
        for length in [0, 5, 44, 60, hello.count - 4] {
            #expect(FirstBytes.tlsServerName(in: hello.prefix(length)) == nil)
        }
        #expect(FirstBytes.serverName(in: Data()) == nil)
    }

    static let suffixes = PublicSuffixList("""
        // A few rules in the list's own format.
        com
        uk
        co.uk
        jp
        *.kawasaki.jp
        !city.kawasaki.jp
        github.io
        // ===END ICANN DOMAINS===
        公司.cn
        cn
        """)

    @Test("the public suffix list: rules, wildcards, exceptions, and the longest rule winning")
    func publicSuffixes() {
        let list = Self.suffixes
        #expect(list.registrable("www.example.com") == "example.com")
        #expect(list.registrable("news.bbc.co.uk") == "bbc.co.uk")
        #expect(list.registrable("user.github.io") == "user.github.io")
        #expect(list.registrable("a.b.user.github.io") == "user.github.io")
        #expect(list.registrable("www.shop.kawasaki.jp") == "www.shop.kawasaki.jp")
        #expect(list.registrable("www.city.kawasaki.jp") == "city.kawasaki.jp")
        #expect(list.registrable("example.xn--55qx5d.cn") == "example.xn--55qx5d.cn")
        #expect(list.registrable("co.uk") == "co.uk")
        // A name under no rule: its last label is the suffix.
        #expect(list.registrable("printer.home.lan") == "home.lan")
    }

    @Test("Punycode round-trips international labels")
    func punycode() {
        #expect(Punycode.encode("bücher") == "bcher-kva")
        #expect(Punycode.encode("公司") == "55qx5d")
        for label in ["münchen", "日本語", "abc", "ελληνικά"] {
            #expect(Punycode.encode(label).flatMap(Punycode.decode) == label)
        }
    }
}
