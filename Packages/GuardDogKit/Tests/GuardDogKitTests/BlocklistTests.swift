import Foundation
import Testing
@testable import GuardDogKit

/// Files kept beside the tests: example lists in each form, and the repository's own files.
enum TestFiles {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Fixtures")
    static let repository = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    static func data(_ name: String) throws -> Data { try Data(contentsOf: folder.appendingPathComponent(name)) }
}

struct BlocklistParserTests {
    @Test("a hosts file: each name once, exactly, without the Mac's own names or what isn't a name")
    func hostsFile() throws {
        let data = try TestFiles.data("hosts.txt")
        #expect(BlocklistParser.detect(data) == .hosts)
        let content = try BlocklistParser.parse(data)
        #expect(content.hosts == ["ads.example.net", "metrics.example.org", "pixel.example.org", "tracker.example.net"])
        #expect(content.domains.isEmpty && content.addresses.isEmpty)
        #expect(content.skipped == 3)
    }

    @Test("a domain list: domains (a leading *. dropped), addresses among them, and what isn't either skipped")
    func domainList() throws {
        let data = try TestFiles.data("domains.txt")
        #expect(BlocklistParser.detect(data) == .domains)
        let content = try BlocklistParser.parse(data)
        #expect(content.domains == ["ads.example.net", "telemetry.example.com", "tracker.example.org"])
        #expect(content.addresses == ["192.0.2.99"])
        #expect(content.skipped == 2)
    }

    @Test("an address list: addresses, ranges and networks with comments; reserved space is left out: catches a list that cuts the Mac off its network")
    func addressList() throws {
        let data = try TestFiles.data("addresses.netset")
        #expect(BlocklistParser.detect(data) == .addresses)
        let content = try BlocklistParser.parse(data)
        #expect(content.addresses == ["192.0.2.10-192.0.2.20", "198.51.100.7", "2001:db8:bad::/48", "203.0.113.0/24"])
        #expect(content.skipped == 5)
    }

    @Test("an ad-blocking filter: only ||domain^ lines, with no options but important; exceptions taken out")
    func adblockFilter() throws {
        let data = try TestFiles.data("adblock.txt")
        #expect(BlocklistParser.detect(data) == .adblock)
        let content = try BlocklistParser.parse(data)
        #expect(content.domains == ["ads.example.net", "pixel.example.org", "tracker.example.org"])
        #expect(content.skipped == 5)
    }

    @Test("a JSON rule group as a blocklist: its denied lists and the rules that deny any process some names")
    func jsonGroup() throws {
        let data = try TestFiles.data("team.lsrules")
        #expect(BlocklistParser.detect(data) == .json)
        let content = try BlocklistParser.parse(data)
        #expect(content.hosts == ["www.blocked.example.net"])
        #expect(content.domains == ["also-blocked.example.com", "blocked.example.com", "denied-by-rule.example.com"])
        #expect(content.addresses == ["192.0.2.50"])
    }

    @Test("a list with nothing to read is refused, as is one that isn't text")
    func emptyLists() {
        #expect(throws: BlocklistError.empty) { try BlocklistParser.parse(Data("# nothing\n\n".utf8)) }
        #expect(throws: BlocklistError.notText) { try BlocklistParser.parse(Data([0x00, 0x01, 0x02, 0x41, 0x00]), format: .domains) }
        #expect(throws: (any Error).self) { try BlocklistParser.parse(Data("{\"rules\": []}".utf8)) }
    }

    @Test("names: two labels or more, letters, digits, hyphens and underscores")
    func names() {
        #expect(BlocklistParser.isName("a.example.net") && BlocklistParser.isName("xn--bcher-kva.example") && BlocklistParser.isName("_dmarc.example.com"))
        #expect(!BlocklistParser.isName("localhost") && !BlocklistParser.isName("a..b") && !BlocklistParser.isName("192.0.2.1")
                && !BlocklistParser.isName("a b.example") && !BlocklistParser.isName(".example.com"))
    }

    @Test("reserved space: private, loopback, link-local, shared, multicast; documentation addresses are not")
    func reservedSpace() {
        for text in ["10.1.0.0/16", "192.168.1.1", "127.0.0.1", "169.254.0.0/16", "100.100.0.1", "224.0.0.251", "0.0.0.0/0", "fe80::1", "fd00::/8", "ff02::fb", "::1"] {
            #expect(AddressPattern(text)?.touchesReservedSpace == true, "\(text)")
        }
        for text in ["192.0.2.1", "203.0.113.0/24", "8.8.4.0/24", "2001:db8::/32", "1.1.1.1"] {
            #expect(AddressPattern(text)?.touchesReservedSpace == false, "\(text)")
        }
    }
}

struct BlocklistIndexTests {
    typealias F = RuleFixtures
    let ads = UUID(), threats = UUID()

    func index() -> BlocklistIndex {
        BlocklistIndex([
            .init(id: ads, content: BlocklistContent(hosts: ["exact.example.net"], domains: ["ads.example.net", "example.org"])),
            .init(id: threats, content: BlocklistContent(domains: ["ads.example.net"], addresses: ["203.0.113.0/24", "198.51.100.7", "192.0.2.10-192.0.2.20",
                                                                                                   "2001:db8:bad::/48"])),
        ])
    }

    @Test("a domain covers its names, a host only itself; the most specific entry is the one that matches")
    func names() throws {
        let index = index()
        let deep = try #require(index.match(host: "a.b.ads.example.net", address: nil))
        #expect(deep.entry == "ads.example.net" && deep.kind == .domain && Set(deep.sources) == [ads, threats])
        #expect(deep.rank.remote == RemoteScore.domain(labels: 3))
        #expect(index.match(host: "exact.example.net", address: nil)?.kind == .host)
        #expect(index.match(host: "sub.exact.example.net", address: nil) == nil)
        #expect(index.match(host: "notads.example.net", address: nil) == nil)
        #expect(index.match(host: "www.example.org", address: nil)?.entry == "example.org")
        #expect(index.entryCount == 7)
    }

    @Test("addresses: networks by length, single addresses, ranges, IPv6; an address entry beats a domain one")
    func addresses() throws {
        let index = index()
        #expect(index.match(host: nil, address: IPAddress("203.0.113.77"))?.entry == "203.0.113.0/24")
        #expect(index.match(host: nil, address: IPAddress("203.0.114.1")) == nil)
        #expect(index.match(host: nil, address: IPAddress("198.51.100.7"))?.rank.remote == RemoteScore.exact)
        #expect(index.match(host: nil, address: IPAddress("192.0.2.15"))?.entry == "192.0.2.10-192.0.2.20")
        #expect(index.match(host: nil, address: IPAddress("192.0.2.21")) == nil)
        #expect(index.match(host: nil, address: IPAddress("2001:db8:bad:1::5"))?.entry == "2001:db8:bad::/48")
        let both = try #require(index.match(host: "www.example.org", address: IPAddress("203.0.113.1")))
        #expect(both.entry == "203.0.113.0/24", "a network ranks above a domain")
    }

    @Test("an entry turned off is passed over for the next one that matches")
    func disabledEntries() {
        let index = index()
        let index2 = BlocklistIndex([.init(id: ads, content: BlocklistContent(domains: ["example.net", "ads.example.net"]))])
        #expect(index.match(host: "ads.example.net", address: nil, disabled: ["ads.example.net"]) == nil)
        #expect(index2.match(host: "x.ads.example.net", address: nil, disabled: ["ads.example.net"])?.entry == "example.net")
    }

    @Test("every entry listed once, names first, with its lists")
    func listing() {
        let entries = index().allEntries()
        #expect(entries.map(\.text) == ["ads.example.net", "exact.example.net", "example.org", "192.0.2.10-192.0.2.20", "198.51.100.7",
                                        "2001:db8:bad::/48", "203.0.113.0/24"])
        #expect(entries.first?.sources.count == 2)
    }

    @Test("a page of entries is the same picked out as from all of them in order, wherever it starts; a search narrows them first")
    func pages() {
        var hosts = (0..<4_000).map { "h\(($0 * 7_919) % 4_000).example.net" }
        hosts.append("both.example.net")
        let domains = (0..<1_500).map { "d\(($0 * 613) % 1_500).example.org" } + ["both.example.net"]
        let addresses = (0..<300).map { "203.0.\($0 / 256).\($0 % 256)" }
        let index = BlocklistIndex([.init(id: ads, content: BlocklistContent(hosts: hosts, domains: domains, addresses: addresses)),
                                    .init(id: threats, content: BlocklistContent(hosts: Array(hosts.prefix(100))))])
        let all = index.allEntries()
        #expect(all.count == 5_802)
        #expect(all.prefix(5_502).allSatisfy { $0.kind != .address } && all.dropFirst(5_502).allSatisfy { $0.kind == .address })
        #expect(zip(all, all.dropFirst()).allSatisfy { $0.kind == .address && $1.kind != .address ? false : $0.kind != $1.kind || $0.text < $1.text })
        let both = all.filter { $0.text == "both.example.net" }
        #expect(both.map(\.kind) == [.host, .domain], "the exact name before the domain, so pages never trade them")
        for (offset, limit) in [(0, 1), (0, 500), (500, 500), (4_000, 2_000), (5_700, 500), (6_000, 10)] {
            let page = index.entries(offset: offset, limit: limit)
            #expect(page.total == 5_802)
            #expect(page.entries.map(\.text) == all.dropFirst(offset).prefix(limit).map(\.text), "offset \(offset), limit \(limit)")
        }
        #expect(index.entries(offset: 0, limit: 0).entries.isEmpty)
        #expect(index.entries(offset: 10, limit: .max).entries.count == 5_792)
        let found = index.entries(where: { $0.containsBytes(Array("h12".utf8)) })
        #expect(found.total == all.filter { $0.text.contains("h12") }.count && found.total > 0)
        let shared = index.entries(where: { $0.containsBytes(Array("h0.".utf8)) })
        #expect(shared.entries.map(\.text) == ["h0.example.net"] && shared.entries.first?.sources.count == 2, "in both lists")
        #expect("ads.example.net".containsBytes(Array("example".utf8)) && !"ads.example.net".containsBytes(Array("exampel".utf8)))
        #expect("ads.example.net".containsBytes([]))
    }

    @Test("picking out the first few in order agrees with putting them all in order")
    func firstInOrder() {
        var generator = SystemRandomNumberGenerator()
        let values = (0..<20_000).map { _ in Int.random(in: 0..<1_000_000, using: &generator) }
        for count in [0, 1, 7, 100, 2_000, 2_499, 2_500, 20_000, 30_000] {
            #expect(BlocklistIndex.first(count, of: values, by: <) == Array(values.sorted().prefix(count)), "\(count)")
        }
    }

    @Test("a lookup among 300,000 entries takes microseconds")
    func speed() throws {
        let domains = (0..<300_000).map { "host\($0).example\($0 % 97).net" }
        let index = BlocklistIndex([.init(id: ads, content: BlocklistContent(domains: domains, addresses: ["203.0.113.0/24"]))])
        let start = Date()
        var found = 0
        for round in 0..<10_000 {
            if index.match(host: "a.b.host\(round * 7).example\(round * 7 % 97).net", address: IPAddress("198.51.100.1")) != nil { found += 1 }
        }
        let each = Date().timeIntervalSince(start) / 10_000
        #expect(found == 10_000)
        #expect(each < 0.000_05, "\(each * 1_000_000) µs each")
    }
}

struct CatalogTests {
    static let catalogURL = TestFiles.repository.appendingPathComponent("GuardDog/Resources/blocklist-catalog.json")

    @Test("the catalog reads, every list at an https address, in a form GuardDog reads, with a license note")
    func catalog() throws {
        let entries = try BlocklistCatalog.load(from: Self.catalogURL)
        #expect(entries.count >= 10)
        #expect(Set(entries.map(\.id)).count == entries.count)
        for entry in entries {
            #expect(Subscription.isValid(entry.url), "\(entry.id)")
            #expect(entry.format != .automatic && entry.format != .json, "\(entry.id)")
            #expect(!entry.license.isEmpty && !entry.maintainer.isEmpty && !entry.description.isEmpty, "\(entry.id)")
        }
        #expect(BlocklistCatalog.categories(entries).first == "Ads & Tracking")
    }

    /// The word GuardDog's catalogs and text never use, spelled so this file doesn't.
    static let unwanted = String(["g", "o", "o", "g", "l", "e"])

    @Test("no catalog and no text GuardDog ships names the one company it leaves out: catches a list or resolver from it slipping in")
    func noUnwantedNames() throws {
        let manager = FileManager.default
        var offenders: [String] = []
        for folder in ["GuardDog", "Helper", "Shared", "Filter", "Packages/GuardDogKit/Sources", "Tools"] {
            let root = TestFiles.repository.appendingPathComponent(folder)
            guard let files = manager.enumerator(at: root, includingPropertiesForKeys: nil) else { continue }
            for case let url as URL in files where ["swift", "json", "plist", "md", "sh", "strings", "txt"].contains(url.pathExtension) {
                let text = try String(contentsOf: url, encoding: .utf8)
                if text.lowercased().contains(Self.unwanted) { offenders.append(url.path.replacingOccurrences(of: TestFiles.repository.path + "/", with: "")) }
            }
        }
        let readme = try String(contentsOf: TestFiles.repository.appendingPathComponent("README.md"), encoding: .utf8)
        if readme.lowercased().contains(Self.unwanted) { offenders.append("README.md") }
        #expect(offenders.isEmpty, "\(offenders)")
    }
}
