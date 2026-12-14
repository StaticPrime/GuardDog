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

    /// A response to "www.example.com" (A) giving 192.0.2.7, followed by a TXT record whose data holds, framed as DNS
    /// over TCP, a whole response of its own giving `forged` to bank.example; and where that frame starts in the response.
    static func smuggling(id: UInt16, forged: [UInt8] = [203, 0, 113, 9]) -> (response: [UInt8], hidden: Int) {
        var inner: [UInt8] = [0x66, 0x66, 0x81, 0x80, 0, 1, 0, 1, 0, 0, 0, 0]
        inner += [4] + Array("bank".utf8) + [7] + Array("example".utf8) + [0, 0, 1, 0, 1]
        inner += [0xC0, 12, 0, 1, 0, 1] + u32(86_400) + [0, 4] + forged
        let frame = Array(DNSFraming.framed(Data(inner)))
        var bytes: [UInt8] = [UInt8(id >> 8), UInt8(id & 0xFF), 0x81, 0x80, 0, 1, 0, 2, 0, 0, 0, 0]
        bytes += [3] + Array("www".utf8) + [7] + Array("example".utf8) + [3] + Array("com".utf8) + [0, 0, 1, 0, 1]
        bytes += [0xC0, 12, 0, 1, 0, 1] + u32(300) + [0, 4, 192, 0, 2, 7]
        bytes += [0xC0, 12, 0, 16, 0, 1] + u32(300) + [0, UInt8(frame.count + 1), UInt8(frame.count)]
        let hidden = bytes.count
        return (bytes + frame, hidden)
    }

    @Test("the resolver's lookups: an answer counts only for a query sent, by ID and question, and once: catches names learned from answers nobody asked for")
    func resolverDatagrams() {
        var lookup = ResolverLookup(isStream: false)
        #expect(lookup.received(Data(Self.response(id: 7)), at: 0).isEmpty, "no query was sent")
        lookup.sent(DNSQuery.make(name: "www.example.com", id: 7), at: 0)
        #expect(lookup.received(Data(Self.response(id: 8)), at: 0).isEmpty, "another ID")
        lookup.sent(DNSQuery.make(name: "other.example.com", id: 9), at: 0)
        #expect(lookup.received(Data(Self.response(id: 9)), at: 0).isEmpty, "another question")
        #expect(lookup.received(Data(Self.response(id: 7)), at: 0).map(\.id) == [7])
        #expect(lookup.received(Data(Self.response(id: 7)), at: 0).isEmpty, "answered already")
        #expect(lookup.received(Data([1, 2, 3]), at: 0).isEmpty && lookup.isReadable, "a datagram that isn't DNS is passed over")
    }

    @Test("the resolver's lookups over TCP are read whole, in order, however the bytes are cut: catches an answer hidden in another's record data at a cut")
    func resolverStream() throws {
        let query = DNSFraming.framed(DNSQuery.make(name: "www.example.com", id: 0x0101))
        let (response, hidden) = Self.smuggling(id: 0x0101)
        let stream = DNSFraming.framed(Data(response))
        // The cut falls where the hidden frame starts, two bytes in for the length before the response.
        let cut = 2 + hidden
        #expect(DNSMessage(Data(stream.suffix(from: cut).dropFirst(2))) != nil, "what's hidden reads as a response by itself")

        var lookup = ResolverLookup(isStream: true)
        lookup.sent(query.prefix(5), at: 0)
        lookup.sent(query.suffix(from: 5), at: 5)
        let first = lookup.received(stream.prefix(cut), at: 0)
        let rest = lookup.received(Data(stream.suffix(from: cut)), at: cut)
        let answers = first + rest
        #expect(answers.count == 1)
        #expect(try #require(answers.first).answers == [DNSMessage.Answer(name: "www.example.com", address: "192.0.2.7", ttl: 300)])
        #expect(!answers.flatMap(\.answers).contains { $0.name == "bank.example" })
        #expect(lookup.isReadable)

        // Bytes handed over again are skipped; bytes past a gap can't be followed, and nothing more is read.
        var again = ResolverLookup(isStream: true)
        again.sent(query, at: 0)
        #expect(again.received(stream.prefix(cut), at: 0).isEmpty)
        #expect(again.received(stream.prefix(cut + 4), at: 0).isEmpty, "the first bytes again, and four more")
        #expect(again.received(Data(stream.suffix(from: cut + 4)), at: cut + 4).count == 1)
        var gap = ResolverLookup(isStream: true)
        gap.sent(query, at: 0)
        #expect(gap.received(Data(stream.suffix(from: cut)), at: cut).isEmpty && !gap.isReadable)
        #expect(gap.received(stream, at: 0).isEmpty, "nothing after a gap")
        var zero = ResolverLookup(isStream: true)
        zero.sent(Data([0, 0, 1]), at: 0)
        #expect(!zero.isReadable, "a message of length zero isn't DNS")
    }

    @Test("a lookup keeps only so many queries waiting for answers")
    func resolverWaitingLimit() {
        var lookup = ResolverLookup(isStream: false)
        for id in 0...UInt16(ResolverLookup.waitingLimit) { lookup.sent(DNSQuery.make(name: "www.example.com", id: id), at: 0) }
        #expect(lookup.received(Data(Self.response(id: 0)), at: 0).isEmpty, "the oldest was forgotten")
        #expect(lookup.received(Data(Self.response(id: 1)), at: 0).count == 1)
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
